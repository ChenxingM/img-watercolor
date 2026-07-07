import SwiftUI
import PainterlyCore

/// The pipeline inspector: every intermediate image the engine produced,
/// with a one-line explanation — the desktop GUI's stage grid, reimagined.
struct StagesSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var available: [StageInfo] {
        StageInfo.all.filter { model.stages[$0.stage] != nil }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 16) {
                    ForEach(available, id: \.stage) { info in
                        NavigationLink(value: info.stage) {
                            card(for: info)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .navigationTitle(String(localized: "Pipeline"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: PipelineStage.self) { stage in
                StagePager(model: model, selection: stage, onDone: { dismiss() })
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                        .accessibilityIdentifier("stages-done")
                }
            }
        }
    }

    private func card(for info: StageInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image = model.stages[info.stage] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            Text(String(localized: info.name))
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
        }
    }
}

private struct StagePager: View {
    @Bindable var model: AppModel
    @State var selection: PipelineStage
    // The sheet's dismiss, not this pushed view's own (which would only pop).
    let onDone: () -> Void

    private var available: [StageInfo] {
        StageInfo.all.filter { model.stages[$0.stage] != nil }
    }

    var body: some View {
        TabView(selection: $selection) {
            ForEach(available, id: \.stage) { info in
                VStack(spacing: 16) {
                    Spacer()
                    if let image = model.stages[info.stage] {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                    }
                    Spacer()
                    VStack(spacing: 6) {
                        Text(String(localized: info.name))
                            .font(.headline)
                        Text(String(localized: info.detail))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
                .tag(info.stage)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        .navigationBarTitleDisplayMode(.inline)
        .background(Color.black.ignoresSafeArea())
        // Pushed views don't inherit the grid's toolbar; without this the
        // sheet's Done button vanishes on the detail page.
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Done")) { onDone() }
                    .accessibilityIdentifier("stages-done")
            }
        }
    }
}
