import Foundation
import Photos

/// Adds downloaded videos to the photo library (Settings → Videos → Save to Photos, or a
/// downloaded video's menu). Asks only to add, never to read. Built nonisolated: Photos runs the
/// change block on its own queue, and a main-actor closure there would crash.
nonisolated enum PhotosSaver {
    /// Whether Koda may add to Photos, asking the first time.
    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// A copy of `file` in Photos; the download itself stays in Koda.
    static func save(_ file: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: file, options: nil)
        }
    }
}
