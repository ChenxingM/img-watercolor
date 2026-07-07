import Photos
import UIKit

enum PhotoSaver {
    enum SaveError: LocalizedError {
        case notAuthorized
        case encodeFailed

        var errorDescription: String? {
            switch self {
            case .notAuthorized:
                String(localized: "Photo library access was denied. Allow adding photos in Settings.")
            case .encodeFailed:
                String(localized: "Could not encode the painting.")
            }
        }
    }

    /// Add-only access: the system prompt fires on the first save, never at
    /// launch, and the app can never read the library. nonisolated so the
    /// multi-second PNG encode of a full-resolution painting stays off the
    /// main actor.
    nonisolated static func save(_ image: UIImage) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw SaveError.notAuthorized
        }
        guard let data = image.pngData() else { throw SaveError.encodeFailed }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }
    }
}
