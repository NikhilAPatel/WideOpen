import MetalKit
import SwiftUI

/// The photo: pinch to inspect, tap to focus.
struct PhotoCanvas: View {
    let model: EditorModel
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let rect = photoRect(in: geo.size)
            ZStack {
                if let renderer = model.renderer, let texture = shown {
                    MetalPhoto(renderer: renderer, texture: texture, rect: rect, depth: model.showDepth)
                }
                if let p = model.focusPoint, !model.showOriginal {
                    FocusMark(distance: model.focus)
                        .position(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture(count: 2).onEnded { _ in
                withAnimation(.snappy) { zoom = zoom > 1.01 ? 1 : 2.5; pan = .zero }
            }.exclusively(before: SpatialTapGesture().onEnded { tap in
                let u = (tap.location.x - rect.minX) / rect.width, v = (tap.location.y - rect.minY) / rect.height
                if (0...1).contains(u), (0...1).contains(v) { model.setFocus(at: CGPoint(x: u, y: v)) }
            }))
            .simultaneousGesture(MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }
                .onEnded { v in zoom = min(max(zoom * v.magnification, 1), 8); if zoom == 1 { pan = .zero } })
            .simultaneousGesture(DragGesture(minimumDistance: 6).updating($drag) { v, s, _ in if zoom > 1 { s = v.translation } }
                .onEnded { v in if zoom > 1 { pan.width += v.translation.width; pan.height += v.translation.height } })
            .accessibilityElement()
            .accessibilityLabel("Photo")
            .accessibilityValue("Focused at \(Param.focus.readout(model.focus))")
            .accessibilityHint("Double-tap to focus on the centre")
            .accessibilityAction { model.setFocus(at: CGPoint(x: 0.5, y: 0.5)) }
        }
        .clipped()
    }

    private var shown: MTLTexture? {
        if model.showOriginal { return model.original }
        if model.showDepth { return model.frame?.focusMap ?? model.original }
        return model.frame?.image ?? model.original
    }

    private func photoRect(in size: CGSize) -> CGRect {
        let a = model.aspect
        let fit = size.width / size.height > a ? CGSize(width: size.height * a, height: size.height)
                                               : CGSize(width: size.width, height: size.width / a)
        let z = min(max(zoom * pinch, 1), 8)
        let w = fit.width * z, h = fit.height * z
        let maxX = max(0, (w - size.width) / 2), maxY = max(0, (h - size.height) / 2)
        let dx = min(max(pan.width + drag.width, -maxX), maxX), dy = min(max(pan.height + drag.height, -maxY), maxY)
        return CGRect(x: (size.width - w) / 2 + dx, y: (size.height - h) / 2 + dy, width: w, height: h)
    }
}

private struct FocusMark: View {
    let distance: Double
    @State private var visible = true
    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .strokeBorder(.engraving, lineWidth: 1.25)
            .frame(width: 44, height: 44)
            .overlay(alignment: .bottom) {
                Text(Param.focus.readout(distance))
                    .font(.engraved).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: .rect(cornerRadius: 3))
                    .fixedSize()
                    .offset(y: 24)
            }
            .opacity(visible ? 1 : 0)
            .task(id: distance) {
                visible = true
                try? await Task.sleep(for: .seconds(1.8))
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.5)) { visible = false } }
            }
    }
}

struct MetalPhoto: UIViewRepresentable {
    let renderer: LensRenderer
    let texture: MTLTexture
    let rect: CGRect
    let depth: Bool

    func makeCoordinator() -> Drawer { Drawer(renderer) }
    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: renderer.device)
        v.colorPixelFormat = .rgba16Float
        (v.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.linearDisplayP3)
        v.clearColor = MTLClearColor(red: 0.0045, green: 0.0045, blue: 0.0045, alpha: 1)
        v.enableSetNeedsDisplay = true
        v.isPaused = true
        v.isUserInteractionEnabled = false
        v.delegate = context.coordinator
        return v
    }
    func updateUIView(_ v: MTKView, context: Context) {
        context.coordinator.texture = texture
        context.coordinator.rect = rect
        context.coordinator.depth = depth
        v.setNeedsDisplay()
    }

    @MainActor final class Drawer: NSObject, MTKViewDelegate {
        let renderer: LensRenderer
        var texture: MTLTexture?
        var rect = CGRect.zero
        var depth = false
        private var pipelines: [Bool: MTLRenderPipelineState] = [:]
        init(_ r: LensRenderer) { renderer = r }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }
        func draw(in view: MTKView) {
            guard let texture, view.bounds.width > 0, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let cb = renderer.queue.makeCommandBuffer(), let e = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
            let isDepth = depth && texture.pixelFormat == .rg16Float
            if pipelines[isDepth] == nil {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = renderer.library.makeFunction(name: "quadVertex")
                d.fragmentFunction = renderer.library.makeFunction(name: isDepth ? "depthFragment" : "quadFragment")
                d.colorAttachments[0].pixelFormat = view.colorPixelFormat
                pipelines[isDepth] = try? renderer.device.makeRenderPipelineState(descriptor: d)
            }
            guard let p = pipelines[isDepth] else { e.endEncoding(); return }
            let b = view.bounds
            var r = SIMD4<Float>(Float(rect.minX / b.width * 2 - 1), Float(1 - rect.maxY / b.height * 2),
                                 Float(rect.maxX / b.width * 2 - 1), Float(1 - rect.minY / b.height * 2))
            e.setRenderPipelineState(p)
            e.setVertexBytes(&r, length: 16, index: 0)
            e.setFragmentTexture(texture, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            e.endEncoding()
            cb.present(drawable)
            cb.commit()
        }
    }
}
