import SwiftUI
import PhotosUI

struct EditorView: View {
    @Bindable var model: AppModel
    @Binding var pickedItem: PhotosPickerItem?

    @State private var showParams = false
    @State private var showStages = false
    @State private var showOriginal = false
    @State private var showSavedBadge = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                canvas
            }
            // Overlay so the transient chip can never nudge the canvas layout.
            // Only mounted with content: an "empty" chip still renders its
            // glass capsule.
            .overlay(alignment: .bottom) {
                if chipVisible { statusChip }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .safeAreaInset(edge: .bottom) { bottomControls }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showParams) {
            ParamsSheet(model: model)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .sheet(isPresented: $showStages) {
            StagesSheet(model: model)
        }
        .sheet(isPresented: Binding(
            get: { model.shareImage != nil },
            set: { if !$0 { model.shareImage = nil } })
        ) {
            if let image = model.shareImage {
                ActivityView(items: [image])
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
        }
        .overlay { exportOverlay }
        .sensoryFeedback(.impact(weight: .light), trigger: model.strokeCount)
        .sensoryFeedback(.success, trigger: model.didSave) { _, new in new }
        .onChange(of: model.didSave) {
            guard model.didSave else { return }
            showSavedBadge = true
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                showSavedBadge = false
                model.didSave = false
            }
        }
    }

    // MARK: Canvas

    private var displayedImage: UIImage? {
        if showOriginal { return model.sourceUIImage }
        return model.canvasImage ?? model.sourceUIImage
    }

    private var canvas: some View {
        Group {
            if let image = displayedImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    // Pre-paint the source stands in for the canvas; dim it so
                    // the first strokes visibly "arrive" on top.
                    .opacity(model.canvasImage == nil && !showOriginal ? 0.35 : 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: .infinity) {
        } onPressingChanged: { pressing in
            // Press-and-hold compare, the Photos-app edit gesture.
            showOriginal = pressing && model.canvasImage != nil
        }
        .accessibilityLabel(String(localized: "Painting canvas"))
        .accessibilityHint(String(localized: "Touch and hold to compare with the original photo"))
    }

    private var chipVisible: Bool {
        switch model.phase {
        case .analyzing, .painting: true
        case .done: showOriginal || showSavedBadge
        case .empty: false
        }
    }

    @ViewBuilder
    private var statusChip: some View {
        Group {
            switch model.phase {
            case .analyzing:
                Label {
                    Text("Analyzing…")
                } icon: {
                    ProgressView()
                }
            case .painting(let f):
                Label {
                    Text("Painting… \(Int(f * 100))%")
                } icon: {
                    ProgressView()
                }
            case .done where showOriginal:
                Text("Original")
            case .done where showSavedBadge:
                Label {
                    Text("Saved to Photos")
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                }
                .accessibilityIdentifier("saved-badge")
            default:
                EmptyView()
            }
        }
        .font(.footnote.weight(.medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .padding(.bottom, 8)
        .animation(.snappy, value: model.phase)
        .animation(.snappy, value: showOriginal)
        .animation(.snappy, value: showSavedBadge)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                model.clearImage()
            } label: {
                Label(String(localized: "Close"), systemImage: "xmark")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                // The share sheet and the parameter/stage sheets are siblings;
                // presenting over an open one silently fails.
                showParams = false
                showStages = false
                Task { await model.prepareShare() }
            } label: {
                Label(String(localized: "Share"), systemImage: "square.and.arrow.up")
            }
            .disabled(!model.hasResult || model.exportProgress != nil)
            .accessibilityIdentifier("share-button")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Task { await model.saveToPhotos() }
            } label: {
                Label(String(localized: "Save to Photos"), systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.glassProminent)
            .disabled(!model.hasResult || model.exportProgress != nil)
            .accessibilityIdentifier("save-button")
        }
    }

    // MARK: Bottom controls

    private var bottomControls: some View {
        VStack(spacing: 14) {
            PresetStrip(model: model)
            GlassEffectContainer(spacing: 24) {
                HStack(spacing: 24) {
                    roundButton("square.grid.2x2", label: String(localized: "Pipeline stages")) {
                        showStages = true
                    }
                    .accessibilityIdentifier("stages-button")
                    roundButton(
                        model.isReplaying ? "stop.fill" : "play.fill",
                        label: model.isReplaying
                            ? String(localized: "Stop replay")
                            : String(localized: "Replay painting process"),
                        disabled: !model.canReplay
                    ) {
                        model.toggleReplay()
                    }
                    .accessibilityIdentifier("replay-button")
                    roundButton("slider.horizontal.3", label: String(localized: "Adjust parameters")) {
                        showParams = true
                    }
                    .accessibilityIdentifier("adjust-button")
                }
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    private func roundButton(
        _ symbol: String, label: String, disabled: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 52, height: 52)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .accessibilityLabel(label)
    }

    // MARK: Export overlay

    @ViewBuilder
    private var exportOverlay: some View {
        if let progress = model.exportProgress {
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea()
                VStack(spacing: 16) {
                    ProgressView(value: progress)
                        .frame(width: 200)
                    Text("Repainting at full resolution…")
                        .font(.subheadline)
                    Button(String(localized: "Cancel"), role: .cancel) {
                        model.cancelExport()
                    }
                }
                .padding(28)
                .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 28))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
            }
            .transition(.opacity)
        }
    }
}
