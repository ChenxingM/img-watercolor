import SwiftUI
import PainterlyCore

/// The pipeline inspector: every intermediate image the engine produced,
/// with a one-line explanation — the desktop GUI's stage grid, reimagined.
struct StagesSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var shareItem: StageShareItem?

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
                        .contextMenu {
                            stageActions(for: info.stage)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle(String(localized: "Pipeline"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: PipelineStage.self) { stage in
                StagePager(model: model, selection: stage,
                           shareItem: $shareItem, onDone: { dismiss() })
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                        .accessibilityIdentifier("stages-done")
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityView(items: [item.image])
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private func stageActions(for stage: PipelineStage) -> some View {
        Button {
            Task { await model.saveStageImage(stage) }
        } label: {
            Label(String(localized: "Save to Photos"), systemImage: "square.and.arrow.down")
        }
        Button {
            if let image = model.stages[stage] {
                shareItem = StageShareItem(image: image)
            }
        } label: {
            Label(String(localized: "Share"), systemImage: "square.and.arrow.up")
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

struct StageShareItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct StagePager: View {
    @Bindable var model: AppModel
    @State var selection: PipelineStage
    @Binding var shareItem: StageShareItem?
    // The sheet's dismiss, not this pushed view's own (which would only pop).
    let onDone: () -> Void
    @State private var savedStage: PipelineStage?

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
                    // Clears the page-control dots the TabView draws at its
                    // bottom edge, which would otherwise sit on the text.
                    .padding(.bottom, 60)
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
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    if let image = model.stages[selection] {
                        shareItem = StageShareItem(image: image)
                    }
                } label: {
                    Label(String(localized: "Share"), systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("stage-share")
                Spacer()
                Button {
                    let stage = selection
                    Task {
                        if await model.saveStageImage(stage) {
                            savedStage = stage
                            try? await Task.sleep(for: .seconds(2))
                            if savedStage == stage { savedStage = nil }
                        }
                    }
                } label: {
                    Label(String(localized: "Save to Photos"),
                          systemImage: savedStage == selection
                          ? "checkmark.circle.fill" : "square.and.arrow.down")
                }
                .accessibilityIdentifier("stage-save")
                .accessibilityValue(savedStage == selection ? "saved" : "")
            }
        }
        .sensoryFeedback(.success, trigger: savedStage) { _, new in new != nil }
    }
}
