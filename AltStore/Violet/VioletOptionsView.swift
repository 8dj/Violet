#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

/// Optional changes before installing. Most installs never show this.
struct VioletOptionsView: View {
    struct Answer { var options: VioletOptions; var tweaks: [URL] }
    let name: String
    let bundle: String
    @State var options: VioletOptions
    let finish: (Answer?) -> Void
    @State private var tweaks = [URL]()
    @State private var failure = ""

    @MainActor static func ask(name: String, bundle: String, start: VioletOptions) async -> Answer? {
        await VioletAlert.sheet { VioletOptionsView(name: name, bundle: bundle, options: start, finish: $0) }
    }

    var body: some View {
        NavigationView {
            VioletPage {
                Section("App") {
                    TextField("Name · \(name)", text: $options.name)
                    TextField("Bundle ID · \(bundle)", text: $options.id).textInputAutocapitalization(.never).disableAutocorrection(true)
                    TextField("Version · keep original", text: $options.version).keyboardType(.numbersAndPunctuation)
                    HStack {
                        SwiftUI.Button(options.icon == nil ? "Change Icon" : "Change Again") { icon() }
                        Spacer()
                        if let data = options.icon, let image = UIImage(data: data) {
                            Image(uiImage: image).resizable().frame(width: 34, height: 34).cornerRadius(8)
                            SwiftUI.Button("Reset") { options.icon = nil }
                        }
                    }.buttonStyle(.borderless)
                }
                Section {
                    ForEach(tweaks, id: \.self) { file in
                        HStack {
                            Label(file.lastPathComponent, systemImage: "puzzlepiece.extension")
                            Spacer()
                            SwiftUI.Button("Remove") { VioletLibrary.discard(file); tweaks.removeAll { $0 == file } }.buttonStyle(.borderless)
                        }
                    }
                    SwiftUI.Button("Add Tweaks (.dylib or .deb)") { add() }
                } header: { Text("Tweaks") } footer: {
                    Text("Tweaks can read everything in the app. Only add ones you trust. Many also need ellekit.dylib.")
                }
                Section {
                    Toggle("Remove app extensions", isOn: $options.removeAll)
                    Toggle("Allow any iPhone or iPad model", isOn: $options.anyDevice)
                    Toggle("Show its files in the Files app", isOn: $options.fileSharing)
                    Toggle("Remove its custom links", isOn: $options.removeSchemes)
                    TextField("Minimum iOS · keep original", text: $options.minimum).keyboardType(.numbersAndPunctuation)
                } footer: { Text("Apple Watch apps, and extensions your profile doesn’t cover, are always left out.") }
                if !failure.isEmpty { Section { Text(failure).foregroundColor(.red) } }
            }
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { SwiftUI.Button("Cancel") { tweaks.forEach(VioletLibrary.discard); finish(nil) } }
                ToolbarItem(placement: .confirmationAction) { SwiftUI.Button("Install") { finish(Answer(options: options, tweaks: tweaks)) } }
            }
        }
        .navigationViewStyle(.stack).tint(VioletBrand.tint)
        .onDisappear { finish(nil) }
    }

    private func add() {
        Task { @MainActor in
            failure = ""
            for url in await VioletAlert.files(["dylib", "deb"].map { UTType(filenameExtension: $0) ?? .data } + [.data], multiple: true) where !tweaks.contains(url) {
                if ["dylib", "deb"].contains(url.pathExtension.lowercased()) { tweaks.append(url) }
                else { VioletLibrary.discard(url); failure = "Choose .dylib or .deb files." }
            }
        }
    }

    private func icon() {
        Task { @MainActor in
            guard let url = await VioletAlert.files([.image]).first else { return }
            defer { VioletLibrary.discard(url) }
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { failure = "Violet can’t open that image."; return }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            options.icon = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 180), format: format).pngData { _ in
                image.draw(in: CGRect(x: 0, y: 0, width: 180, height: 180))
            }
        }
    }
}
#endif
