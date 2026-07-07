import SwiftUI
import Synchronization
import PainterlyCore

/// Cross-thread cancellation handle: the engine polls it from its render
/// thread while the UI flips it from the main actor (hence nonisolated —
/// the app target defaults new types to MainActor).
nonisolated final class CancelToken: Sendable {
    private let flag = Mutex(false)
    func cancel() { flag.withLock { $0 = true } }
    var isCancelled: Bool { flag.withLock { $0 } }
}

@MainActor @Observable
final class AppModel {

    enum Phase: Equatable {
        case empty
        case analyzing
        case painting(Double)
        case done
    }

    // MARK: Source

    private(set) var sourceImage: RGB8Image?
    private(set) var sourceUIImage: UIImage?
    // One session per photo: it caches K-Means/flow intermediates so slider
    // scrubs only re-run the stages whose parameters changed.
    private var session: PipelineSession?

    // MARK: Parameters

    var params = PipelineParams()
    var selectedPresetID: String? = StylePreset.classic.id

    // MARK: Render state

    private(set) var phase: Phase = .empty
    private(set) var canvasImage: UIImage?
    private(set) var stages: [PipelineStage: UIImage] = [:]
    private(set) var result: PipelineResult?
    // Replay frames kept JPEG-compressed: raw canvas frames would hold
    // ~140 MB at the largest canvas size, JPEGs a few MB.
    private var frames: [Data] = []
    private(set) var isReplaying = false
    private(set) var strokeCount = 0

    // MARK: Export state

    private(set) var exportProgress: Double?
    var shareImage: UIImage?
    var errorMessage: String?
    var didSave = false

    var hasResult: Bool { result != nil }
    var canReplay: Bool { !frames.isEmpty }

    private var renderToken: CancelToken?
    private var debounceTask: Task<Void, Never>?
    private var replayTask: Task<Void, Never>?
    private var exportToken: CancelToken?
    // Full-res rendering is expensive; save-then-share should not pay twice.
    private var fullResCache: (params: PipelineParams, image: UIImage)?

    // MARK: - Source selection

    func loadImage(_ uiImage: UIImage) {
        guard let rgb = uiImage.makeRGB8Image() else {
            errorMessage = String(localized: "This image could not be loaded.")
            return
        }
        cancelAllWork()
        sourceImage = rgb
        sourceUIImage = uiImage
        session = PipelineSession(input: rgb)
        stages = [:]
        result = nil
        frames = []
        canvasImage = nil
        fullResCache = nil
        startRender()
    }

    func loadSamplePhoto() {
        guard let sample = UIImage(named: "SamplePhoto") else { return }
        loadImage(sample)
    }

    func clearImage() {
        cancelAllWork()
        sourceImage = nil
        sourceUIImage = nil
        session = nil
        stages = [:]
        result = nil
        frames = []
        canvasImage = nil
        fullResCache = nil
        phase = .empty
    }

    // MARK: - Parameter changes

    func apply(preset: StylePreset) {
        selectedPresetID = preset.id
        params = preset.params
        startRender()
    }

    /// Slider scrubbing calls this on every change; the debounce keeps the
    /// engine from restarting dozens of times per second while still feeling
    /// live (a full canvas pass is sub-second).
    func paramsDidChange() {
        selectedPresetID = matchingPresetID()
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            startRender()
        }
    }

    private func matchingPresetID() -> String? {
        StylePreset.all.first { $0.params == params }?.id
    }

    // MARK: - Rendering

    private enum RenderEvent: Sendable {
        case stage(PipelineStage, CGImage)
        case progress(Float, CGImage, frame: Data?)
        case finished(PipelineResult, frames: [Data])
        case aborted
    }

    func startRender() {
        guard let session, let sourceUI = sourceUIImage else { return }
        renderToken?.cancel()
        replayTask?.cancel()
        isReplaying = false
        let token = CancelToken()
        renderToken = token
        let p = params
        phase = .analyzing
        // The engine re-emits the source as its first stage; reuse the UIImage
        // we already have instead of round-tripping a full-size photo through
        // CGImage on every re-render.
        stages[.original] = sourceUI

        let (stream, continuation) = AsyncStream.makeStream(of: RenderEvent.self)
        Task.detached(priority: .userInitiated) {
            var frames: [Data] = []
            let result = session.run(
                params: p,
                onStage: { s, img in
                    guard s != .original else { return }
                    if let cg = img.makeCGImage() { continuation.yield(.stage(s, cg)) }
                },
                onPaintProgress: { f, img in
                    guard let cg = img.makeCGImage() else { return }
                    let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.8)
                    if let jpeg { frames.append(jpeg) }
                    continuation.yield(.progress(f, cg, frame: jpeg))
                },
                shouldContinue: { !token.isCancelled })
            if let result {
                continuation.yield(.finished(result, frames: frames))
            } else {
                continuation.yield(.aborted)
            }
            continuation.finish()
        }
        Task {
            for await event in stream {
                guard renderToken === token else { break }
                handle(event)
            }
        }
    }

    private func handle(_ event: RenderEvent) {
        switch event {
        case .stage(let stage, let cg):
            stages[stage] = UIImage(cgImage: cg)
        case .progress(let f, let cg, _):
            phase = .painting(Double(f))
            canvasImage = UIImage(cgImage: cg)
        case .finished(let res, let frames):
            result = res
            self.frames = frames
            strokeCount = res.strokeCount
            canvasImage = stages[.painting]
            fullResCache = nil
            phase = .done
        case .aborted:
            break
        }
    }

    private func cancelAllWork() {
        renderToken?.cancel()
        // Drop the reference too: already-buffered stream events from the
        // cancelled render must not resurrect UI state after clearImage.
        renderToken = nil
        debounceTask?.cancel()
        replayTask?.cancel()
        exportToken?.cancel()
        exportProgress = nil
        isReplaying = false
    }

    // MARK: - Process replay

    func toggleReplay() {
        if isReplaying {
            replayTask?.cancel()
            isReplaying = false
            canvasImage = stages[.painting]
            return
        }
        guard !frames.isEmpty else { return }
        isReplaying = true
        let frames = self.frames
        replayTask = Task {
            for frame in frames {
                guard !Task.isCancelled else { return }
                if let image = UIImage(data: frame) {
                    canvasImage = image
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
            guard !Task.isCancelled else { return }
            canvasImage = stages[.painting]
            isReplaying = false
        }
    }

    // MARK: - Export

    /// Replays all strokes at the source photo's resolution — same look,
    /// clean stroke edges instead of interpolation blur.
    private func fullResImage() async -> UIImage? {
        guard let result, let source = sourceImage else { return nil }
        if let cached = fullResCache, cached.params == params {
            return cached.image
        }
        // Nothing to gain when the photo is no bigger than the canvas.
        if max(source.width, source.height) <= max(result.canvasWidth, result.canvasHeight) {
            return stages[.painting]
        }
        exportToken?.cancel()
        let token = CancelToken()
        exportToken = token
        exportProgress = 0
        // A re-render can land while the replay runs; snapshot the params the
        // result actually came from so the cache never pairs new params with
        // an old image.
        let paramsSnapshot = params

        let (stream, continuation) = AsyncStream.makeStream(of: Float.self)
        let render = Task.detached(priority: .userInitiated) { [result] () -> CGImage? in
            let img = Pipeline.renderFullResolution(
                result: result, outWidth: source.width, outHeight: source.height,
                onProgress: { continuation.yield($0) },
                shouldContinue: { !token.isCancelled })
            continuation.finish()
            return img?.makeCGImage()
        }
        Task {
            for await f in stream {
                guard exportToken === token else { break }
                exportProgress = Double(f)
            }
        }
        let cg = await render.value
        if exportToken === token {
            exportProgress = nil
        }
        guard let cg, !token.isCancelled else { return nil }
        let image = UIImage(cgImage: cg)
        fullResCache = (paramsSnapshot, image)
        return image
    }

    func saveToPhotos() async {
        guard let image = await fullResImage() else { return }
        do {
            try await PhotoSaver.save(image)
            didSave = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Saves an intermediate stage image as displayed (canvas resolution;
    /// stages are analysis artifacts, not paintings worth a full-res replay).
    @discardableResult
    func saveStageImage(_ stage: PipelineStage) async -> Bool {
        guard let image = stages[stage] else { return false }
        do {
            try await PhotoSaver.save(image)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func prepareShare() async {
        shareImage = await fullResImage()
    }

    func cancelExport() {
        exportToken?.cancel()
        exportProgress = nil
    }
}
