import SwiftUI
import PainterlyCore

struct ParamsSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    slider("Colors", value: intBinding(\.palette), in: 8...128, step: 4, unit: "")
                    slider("Detail Size", value: intBinding(\.pixels), in: 40...300, step: 10, unit: "px")
                    slider("Canvas Size", value: intBinding(\.resolution), in: 120...720, step: 20, unit: "px")
                } header: {
                    Text("Summarization")
                } footer: {
                    Text("Smaller values mean stronger abstraction — like the painter squinting harder.")
                }

                Section("Brushwork") {
                    slider("Brush Size", value: floatBinding(\.brushSize), in: 4...40, step: 1, unit: "px")
                    slider("Stroke Length", value: floatBinding(\.brushLength), in: 1...10, step: 0.5, unit: "×")
                    slider("Stroke Density", value: floatBinding(\.strokesScale), in: 0.3...3, step: 0.1, unit: "×")
                    slider("Wetness", value: floatBinding(\.wet), in: 0...0.6, step: 0.02, unit: "")
                }

                Section("Brush Shapes") {
                    brushPicker("Hard Brush", keyPath: \.hardBrush)
                    brushPicker("Standard Brush", keyPath: \.standardBrush)
                    brushPicker("Soft Brush", keyPath: \.softBrush)
                }

                Section("Advanced") {
                    Picker(String(localized: "Color Space"), selection: colorSpaceBinding) {
                        Text(verbatim: "RGB").tag(ColorSpace.rgb)
                        Text(verbatim: "Lab").tag(ColorSpace.lab)
                    }
                    .pickerStyle(.segmented)
                    slider("Posterize Blur", value: floatBinding(\.posterizeBlur), in: 0...8, step: 0.5, unit: "")
                    slider("Flow Smoothing", value: floatBinding(\.normalBlur), in: 0.5...20, step: 0.5, unit: "")
                    slider("Saturation", value: floatBinding(\.saturation), in: 0.8...1.6, step: 0.05, unit: "×")
                }

                Section {
                    Button(String(localized: "Reset to Classic"), role: .destructive) {
                        model.apply(preset: .classic)
                    }
                }
            }
            .navigationTitle(String(localized: "Adjust"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                        .accessibilityIdentifier("params-done")
                }
            }
        }
    }

    // MARK: Rows

    private func slider(
        _ title: String.LocalizationValue, value: Binding<Double>,
        in range: ClosedRange<Double>, step: Double, unit: String
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(String(localized: title))
                Spacer()
                Text(verbatim: readout(value.wrappedValue, step: step) + (unit.isEmpty ? "" : " \(unit)"))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step) {
                Text(String(localized: title))
            }
        }
        .padding(.vertical, 2)
    }

    private func readout(_ v: Double, step: Double) -> String {
        step == step.rounded() ? String(Int(v)) : String(format: step < 0.1 ? "%.2f" : "%.1f", v)
    }

    private func brushPicker(
        _ title: String.LocalizationValue, keyPath: WritableKeyPath<PipelineParams, String>
    ) -> some View {
        Picker(String(localized: title), selection: Binding(
            get: { model.params[keyPath: keyPath] },
            set: { model.params[keyPath: keyPath] = $0; model.paramsDidChange() })
        ) {
            ForEach(PipelineParams.brushChoices, id: \.self) { name in
                Text(Self.brushDisplayName(name)).tag(name)
            }
        }
        .pickerStyle(.menu)
    }

    static func brushDisplayName(_ raw: String) -> String {
        switch raw {
        case "triangle": String(localized: "Knife")
        case "flat": String(localized: "Flat")
        case "soft": String(localized: "Soft Round")
        case "oil": String(localized: "Oil")
        case "pastel": String(localized: "Pastel Stick")
        case "charcoal": String(localized: "Charcoal Stick")
        default: raw
        }
    }

    // MARK: Bindings

    private func intBinding(_ keyPath: WritableKeyPath<PipelineParams, Int>) -> Binding<Double> {
        Binding(
            get: { Double(model.params[keyPath: keyPath]) },
            set: { model.params[keyPath: keyPath] = Int($0); model.paramsDidChange() })
    }

    private func floatBinding(_ keyPath: WritableKeyPath<PipelineParams, Float>) -> Binding<Double> {
        Binding(
            get: { Double(model.params[keyPath: keyPath]) },
            set: { model.params[keyPath: keyPath] = Float($0); model.paramsDidChange() })
    }

    private var colorSpaceBinding: Binding<ColorSpace> {
        Binding(
            get: { model.params.colorSpace },
            set: { model.params.colorSpace = $0; model.paramsDidChange() })
    }
}
