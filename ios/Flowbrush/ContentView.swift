import SwiftUI
import PhotosUI

struct ContentView: View {
    @State private var model = AppModel()
    @State private var pickedItem: PhotosPickerItem?

    var body: some View {
        Group {
            if model.phase == .empty {
                EmptyStateView(model: model, pickedItem: $pickedItem)
            } else {
                EditorView(model: model, pickedItem: $pickedItem)
            }
        }
        .onChange(of: pickedItem) {
            guard let item = pickedItem else { return }
            pickedItem = nil
            Task {
                // Data + UIImage instead of loadTransferable(Image.self): the
                // engine needs raw pixels, not a SwiftUI view.
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data)
                else {
                    model.errorMessage = String(localized: "This image could not be loaded.")
                    return
                }
                model.loadImage(image)
            }
        }
        .alert(
            String(localized: "Something went wrong"),
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

#Preview {
    ContentView()
}
