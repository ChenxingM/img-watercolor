import SwiftUI
import PhotosUI

struct EmptyStateView: View {
    var model: AppModel
    @Binding var pickedItem: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "paintbrush.pointed.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
                .padding(.bottom, 8)
            Text("Flowbrush")
                .font(.largeTitle.bold())
            Text("Turn a photo into a flowing painting, stroke by stroke.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
            PhotosPicker(selection: $pickedItem, matching: .images) {
                Label(String(localized: "Choose Photo"), systemImage: "photo.on.rectangle")
                    .font(.headline)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .accessibilityIdentifier("choose-photo")
            Button {
                model.loadSamplePhoto()
            } label: {
                Text("Try a Sample")
                    .font(.subheadline)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("try-sample")
            .padding(.top, 4)
            .padding(.bottom, 44)
        }
    }
}
