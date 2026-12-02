@preconcurrency import AVFoundation
import Observation
import SwiftUI
import UIKit

/// The capture session. Everything here runs on its own queue.
final class CaptureService: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "wideopen.capture")
    private var input: AVCaptureDeviceInput?
    private var inFlight: [Int64: PhotoCatcher] = [:]

    struct Lens: Sendable {
        /// Zoom factors as the person reads them (0.5×, 1×, 2×) and as the device takes them.
        var stops: [(label: Double, factor: Double)]
        var displayMultiplier: Double
        var range: ClosedRange<Double>
        var hasFlash: Bool
    }

    func start(_ position: AVCaptureDevice.Position) async -> (AVCaptureDevice, Lens)? {
        await withCheckedContinuation { c in
            queue.async {
                let r = self.configure(position)
                if r != nil, !self.session.isRunning { self.session.startRunning() }
                c.resume(returning: r)
            }
        }
    }
    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    private static func device(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let back: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        let front: [AVCaptureDevice.DeviceType] = [.builtInInnerUltraWideCamera, .builtInOuterUltraWideCamera, .builtInTrueDepthCamera, .builtInWideAngleCamera]
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: position == .back ? back : front, mediaType: .video, position: position).devices
        // A Duo has two front cameras; skip one that can't see anything right now.
        return found.first { !$0.isSuspended } ?? found.first
    }

    private func configure(_ position: AVCaptureDevice.Position) -> (AVCaptureDevice, Lens)? {
        guard let device = Self.device(position) else { return nil }
        if input?.device != device {
            guard let new = try? AVCaptureDeviceInput(device: device) else { return nil }
            session.beginConfiguration()
            session.sessionPreset = .photo
            if let input { session.removeInput(input) }
            if session.canAddInput(new) { session.addInput(new); input = new }
            if !session.outputs.contains(output), session.canAddOutput(output) { session.addOutput(output) }
            output.maxPhotoQualityPrioritization = .quality
            // 12 MP: what the darkroom works at.
            if let best = device.activeFormat.supportedMaxPhotoDimensions.filter({ $0.width <= 4224 }).max(by: { $0.width < $1.width })
                ?? device.activeFormat.supportedMaxPhotoDimensions.first { output.maxPhotoDimensions = best }
            if output.isResponsiveCaptureSupported { output.isResponsiveCaptureEnabled = true }
            session.commitConfiguration()
        }
        let m = Double(device.displayVideoZoomFactorMultiplier)
        var factors = [Double(device.minAvailableVideoZoomFactor)] + device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
            + device.activeFormat.secondaryNativeResolutionZoomFactors.map(Double.init)
        factors = Array(Set(factors)).sorted().filter { $0 * m <= 8 }
        let lens = Lens(stops: factors.map { ($0 * m, $0) }, displayMultiplier: m,
                        range: Double(device.minAvailableVideoZoomFactor)...min(Double(device.maxAvailableVideoZoomFactor), 10 / max(m, 0.1)),
                        hasFlash: device.hasFlash)
        return (device, lens)
    }

    func zoom(_ factor: Double, ramp: Bool) {
        queue.async {
            guard let d = self.input?.device, (try? d.lockForConfiguration()) != nil else { return }
            let f = min(max(CGFloat(factor), d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
            if ramp { d.ramp(toVideoZoomFactor: f, withRate: 12) } else { d.videoZoomFactor = f }
            d.unlockForConfiguration()
        }
    }

    func focus(at p: CGPoint) {
        queue.async {
            guard let d = self.input?.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.autoFocus) { d.focusPointOfInterest = p; d.focusMode = .autoFocus }
            if d.isExposurePointOfInterestSupported, d.isExposureModeSupported(.continuousAutoExposure) { d.exposurePointOfInterest = p; d.exposureMode = .continuousAutoExposure }
            d.isSubjectAreaChangeMonitoringEnabled = true
            d.unlockForConfiguration()
        }
    }

    func capture(flash: AVCaptureDevice.FlashMode, angle: CGFloat) async -> Data? {
        await withCheckedContinuation { c in
            queue.async {
                guard self.session.isRunning, let conn = self.output.connection(with: .video) else { c.resume(returning: nil); return }
                if conn.isVideoRotationAngleSupported(angle) { conn.videoRotationAngle = angle }
                let s = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                s.maxPhotoDimensions = self.output.maxPhotoDimensions
                s.photoQualityPrioritization = .quality
                if self.output.supportedFlashModes.contains(flash) { s.flashMode = flash }
                let id = s.uniqueID
                let catcher = PhotoCatcher { data in
                    self.queue.async { self.inFlight[id] = nil }
                    c.resume(returning: data)
                }
                self.inFlight[id] = catcher
                self.output.capturePhoto(with: s, delegate: catcher)
            }
        }
    }
}

private final class PhotoCatcher: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private var done: ((Data?) -> Void)?
    private var data: Data?
    init(_ done: @escaping (Data?) -> Void) { self.done = done }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if error == nil { data = photo.fileDataRepresentation() }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor s: AVCaptureResolvedPhotoSettings, error: Error?) {
        done?(data); done = nil
    }
}

@MainActor @Observable
final class CameraModel {
    enum State: Equatable { case starting, running, denied, none }

    private(set) var state = State.starting
    private(set) var position = AVCaptureDevice.Position.back
    private(set) var stops: [(label: Double, factor: Double)] = []
    private(set) var zoom = 1.0 // device factor
    private(set) var hasFlash = false
    var flash = AVCaptureDevice.FlashMode.off
    private(set) var focusPoint: CGPoint?
    private(set) var shutterCount = 0
    private(set) var busy = false
    /// Portrait or landscape picture, following how the phone is held.
    var captureAngle: CGFloat = 90
    var previewAngle: CGFloat = 90
    private(set) var device: AVCaptureDevice?
    /// Simulator stand-in for a viewfinder picture.
    private(set) var standIn: CGImage?
    @ObservationIgnored private var standInData: Data?
    @ObservationIgnored private var multiplier = 1.0
    @ObservationIgnored private var range = 1.0...1.0
    @ObservationIgnored let service = CaptureService()

    var aspect: CGFloat {
        if let standIn { return CGFloat(standIn.width) / CGFloat(standIn.height) }
        return previewAngle == 0 || previewAngle == 180 ? 4.0 / 3 : 3.0 / 4
    }
    var zoomLabel: Double { zoom * multiplier }

    func start() async {
        #if targetEnvironment(simulator)
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-photo"), i + 1 < a.count, let d = try? Data(contentsOf: URL(fileURLWithPath: a[i + 1])) {
            standInData = d
            standIn = try? PhotoFile.load(d).image
            stops = [(0.5, 1), (1, 2), (2, 4)]; zoom = 2; multiplier = 0.5; hasFlash = true
            state = .running
        } else { state = .none }
        #else
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined: if !(await AVCaptureDevice.requestAccess(for: .video)) { state = .denied; return }
        default: state = .denied; return
        }
        guard let (device, lens) = await service.start(position) else { state = .none; return }
        self.device = device
        stops = lens.stops; multiplier = lens.displayMultiplier; range = lens.range; hasFlash = lens.hasFlash
        // Open on 1×.
        let one = min(max(1 / multiplier, range.lowerBound), range.upperBound)
        setZoom(one, ramp: false)
        state = .running
        #endif
    }

    func stop() { service.stop() }

    func flip() async {
        position = position == .back ? .front : .back
        focusPoint = nil
        await start()
    }

    func setZoom(_ factor: Double, ramp: Bool = true) {
        let f = standIn == nil ? min(max(factor, range.lowerBound), range.upperBound) : factor
        zoom = f
        service.zoom(f, ramp: ramp)
    }

    /// - Parameters: the tap in the picture (0…1) and in the sensor's coordinates.
    func tap(picture: CGPoint, device p: CGPoint?) {
        focusPoint = picture
        if let p { service.focus(at: p) }
    }
    func clearFocus() { focusPoint = nil }

    /// - Returns: the photo, and where it was focused if the photographer chose.
    func shoot() async -> (Data, CGPoint?)? {
        guard state == .running, !busy else { return nil }
        busy = true
        shutterCount += 1
        defer { busy = false }
        // The front camera's viewfinder is mirrored; its photo isn't.
        let point = focusPoint.map { position == .front ? CGPoint(x: 1 - $0.x, y: $0.y) : $0 }
        if let standInData { return (standInData, point) }
        guard let data = await service.capture(flash: hasFlash ? flash : .off, angle: captureAngle) else { return nil }
        return (data, point)
    }
}

/// The live viewfinder.
struct Viewfinder: UIViewRepresentable {
    let camera: CameraModel
    let onTap: (CGPoint, CGPoint?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.layerPreview.session = camera.service.session
        v.layerPreview.videoGravity = .resizeAspectFill
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(PreviewView.tapped)))
        return v
    }
    func updateUIView(_ v: PreviewView, context: Context) {
        v.onTap = onTap
        context.coordinator.follow(camera, v)
    }

    @MainActor final class Coordinator {
        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var watch: [NSKeyValueObservation] = []
        private weak var device: AVCaptureDevice?

        func follow(_ camera: CameraModel, _ v: PreviewView) {
            guard let d = camera.device, d !== device else { return }
            device = d
            let r = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: v.layerPreview)
            rotation = r
            let apply = { @MainActor [weak camera, weak v] in
                guard let camera, let v else { return }
                let a = r.videoRotationAngleForHorizonLevelPreview
                if let c = v.layerPreview.connection, c.isVideoRotationAngleSupported(a) { c.videoRotationAngle = a }
                if camera.previewAngle != a { camera.previewAngle = a }
                let cap = r.videoRotationAngleForHorizonLevelCapture
                if camera.captureAngle != cap { camera.captureAngle = cap }
            }
            watch = [r.observe(\.videoRotationAngleForHorizonLevelPreview) { _, _ in Task { @MainActor in apply() } },
                     r.observe(\.videoRotationAngleForHorizonLevelCapture) { _, _ in Task { @MainActor in apply() } }]
            Task { apply() }
        }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var layerPreview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onTap: (CGPoint, CGPoint?) -> Void = { _, _ in }
        @objc func tapped(_ g: UITapGestureRecognizer) {
            let p = g.location(in: self)
            guard bounds.width > 0, bounds.height > 0 else { return }
            onTap(CGPoint(x: p.x / bounds.width, y: p.y / bounds.height), layerPreview.captureDevicePointConverted(fromLayerPoint: p))
        }
    }
}
