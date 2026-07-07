import SwiftUI
import UIKit

/// UIActivityViewController wrapper: ShareLink wants its payload up front,
/// but the full-resolution repaint only happens after the user asks to share.
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
