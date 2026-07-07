import SwiftUI

struct PresetStrip: View {
    @Bindable var model: AppModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    ForEach(StylePreset.all) { preset in
                        chip(for: preset)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .scrollClipDisabled()
        .sensoryFeedback(.selection, trigger: model.selectedPresetID)
    }

    private func chip(for preset: StylePreset) -> some View {
        let selected = model.selectedPresetID == preset.id
        return Button {
            model.apply(preset: preset)
        } label: {
            Label(String(localized: preset.name), systemImage: preset.symbol)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
        .foregroundStyle(selected ? Color.accentColor : .primary)
        .glassEffect(
            selected ? .regular.tint(.accentColor.opacity(0.25)).interactive()
                     : .regular.interactive(),
            in: .capsule)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
