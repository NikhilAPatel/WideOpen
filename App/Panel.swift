import SwiftUI

struct ControlPanel: View {
    @Bindable var model: EditorModel
    let roomy: Bool
    @State private var group: Param.Group = .lens
    @State private var selected: [Param.Group: Param] = [:]

    var body: some View {
        VStack(spacing: roomy ? 20 : 10) {
            if roomy { Spacer(minLength: 0) }
            Group {
                if group == .lens {
                    LensShelf(model: model, grid: roomy)
                } else {
                    ParamControls(model: model, group: group, selected: binding(for: group))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: roomy ? nil : 178) // the photo must not move when tabs change
            if roomy { Spacer(minLength: 0) }
            GroupTabs(group: $group)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: roomy ? .infinity : nil)
        .background(.ground)
    }

    private func binding(for g: Param.Group) -> Binding<Param> {
        Binding { selected[g] ?? g.params[0] } set: { selected[g] = $0 }
    }
}

private struct GroupTabs: View {
    @Binding var group: Param.Group
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Param.Group.allCases) { g in
                Button { withAnimation(.snappy(duration: 0.2)) { group = g } } label: {
                    Text(g.rawValue)
                        .font(.subheadline.weight(group == g ? .semibold : .regular))
                        .foregroundStyle(group == g ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.62)))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(group == g ? AnyShapeStyle(Color.rule) : AnyShapeStyle(.clear), in: .capsule)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(group == g ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
    }
}

private struct ParamControls: View {
    @Bindable var model: EditorModel
    let group: Param.Group
    @Binding var selected: Param

    var body: some View {
        VStack(spacing: 10) {
            RingDial(param: selected, value: value)
                .id(selected)
            HStack(spacing: 4) {
                ForEach(group.params) { p in
                    Button { selected = p } label: {
                        Text(p.name)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(p == selected ? AnyShapeStyle(.engraving) : AnyShapeStyle(.white.opacity(0.7)))
                            .padding(.horizontal, 10).frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(p == selected ? .isSelected : [])
                }
            }
            if group == .blur {
                Picker("Framing", selection: $model.settings.mapping) {
                    Text("Same framing").tag(DistanceMapping.sameFraming)
                    Text("Same position").tag(DistanceMapping.samePosition)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 300)
                .padding(.horizontal, 16)
            }
        }
    }

    private var value: Binding<Double> {
        let p = selected
        return Binding {
            p == .focus ? model.focus : p.get(model.settings)
        } set: { v in
            if p == .focus { model.focus = v } else { p.set(&model.settings, v) }
        }
    }
}

private struct LensShelf: View {
    let model: EditorModel
    let grid: Bool
    var body: some View {
        if grid {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 10)], spacing: 14) { cards }
                    .padding(.horizontal, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) { cards }.padding(.horizontal, 16)
            }
        }
    }
    @ViewBuilder private var cards: some View {
        ForEach(LensPreset.all) { p in
            LensCard(preset: p, image: model.thumbnails[p.id], selected: model.presetID == p.id) { model.apply(p) }
                .frame(width: grid ? nil : 128)
        }
    }
}

/// A lens is shown by what it does to a point of light.
private struct LensCard: View {
    let preset: LensPreset
    let image: CGImage?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    Color.black
                    if let image {
                        Image(decorative: image, scale: 2).resizable().scaledToFill()
                    }
                }
                .aspectRatio(264.0 / 168.0, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? AnyShapeStyle(.engraving) : AnyShapeStyle(Color.rule), lineWidth: selected ? 2 : 1) }
                Text(preset.name).font(.footnote.weight(.semibold)).foregroundStyle(.white)
                Text("f/\(preset.settings.aperture.formatted(.number.precision(.fractionLength(1))))")
                    .font(.engraved).foregroundStyle(selected ? AnyShapeStyle(.engraving) : AnyShapeStyle(.white.opacity(0.65)))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.name), \(preset.design)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
