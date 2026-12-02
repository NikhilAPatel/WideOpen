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
                    LensShelf(selected: model.presetID, grid: roomy) { model.apply($0) }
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
