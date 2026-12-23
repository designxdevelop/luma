import ImageIO
import ImagePlayground
import SwiftUI
import LumaCore

// Pictures people make for their scenes in Apple's Image Playground. Each is one
// file on this device, named by scene. Luma never syncs, exports or backs them up.

extension HomeStore {
    // Demo scenes are new on every launch, so their pictures go where the system cleans up.
    // ponytail: a scene deleted on another device leaves its file here; sweep the folder if that adds up.
    private func artworkFile(_ id: UUID) -> URL {
        (demo ? URL.temporaryDirectory : storageFolder).appending(path: "scene-artwork/\(id.uuidString)")
    }

    /// The picture made for a scene. Read once, then kept in memory (about 4 MB each).
    func artwork(for id: UUID) -> CGImage? {
        _ = artworkRevision // so views redraw when a picture is added or removed
        if let loaded = loadedArtwork[id] { return loaded }
        let image = (try? Data(contentsOf: artworkFile(id))).flatMap(artworkImage)
        loadedArtwork[id] = .some(image)
        return image
    }

    func saveArtwork(from url: URL, for id: UUID) throws {
        let data = try Data(contentsOf: url), file = artworkFile(id)
        guard let image = artworkImage(data) else { throw LumaError.message("Luma couldn't read the new picture. Try creating it again.") }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        loadedArtwork[id] = image
        artworkRevision += 1
    }

    func removeArtwork(for id: UUID) {
        try? FileManager.default.removeItem(at: artworkFile(id)) // most scenes have none
        loadedArtwork[id] = .some(nil)
        artworkRevision += 1
    }

    private func artworkImage(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1290, // the widest iPhone
            ] as CFDictionary)
        }
    }
}

/// "Create Artwork…", shown only where Image Playground can be used.
@available(iOS 18.4, macOS 15.4, *)
struct CreateArtworkButton: View {
    let action: () -> Void
    @Environment(\.supportsImagePlayground) private var supported
    var body: some View {
        if supported { Button("Create Artwork…", systemImage: "apple.image.playground", action: action) }
    }
}

/// Behind the white name on a picture: dark enough for 4.5:1 even where the picture is white.
struct PictureShade: View {
    static let opacity = 0.56
    var body: some View {
        let shade = Color.black.opacity(Self.opacity)
        shade.overlay(alignment: .top) {
            LinearGradient(colors: [.clear, shade], startPoint: .top, endPoint: .bottom).frame(height: 30).alignmentGuide(.top) { $0[.bottom] }
        }
    }
}

extension View {
    /// Image Playground, starting from the scene's name and landscape. Apple's own
    /// styles only: no outside provider, and no emoji, which wouldn't be a picture file.
    @ViewBuilder func artworkSheet(isPresented: Binding<Bool>, scene: LightScene?, save: @escaping (URL) -> Void) -> some View {
        if #available(iOS 18.4, macOS 15.4, *) {
            let sheet = imagePlaygroundSheet(isPresented: isPresented, concepts: scene.map { [.text($0.name), .text(Landscape(symbol: $0.symbol).prompt)] } ?? [], onCompletion: save)
            let styles: [ImagePlaygroundStyle] = [.illustration, .animation, .sketch]
            #if compiler(>=6.4)
            if #available(iOS 27, macOS 27, *) {
                sheet.imagePlaygroundGenerationStyle(.illustration, in: styles + [.any]).imagePlaygroundOptions(.sceneArtwork)
            } else {
                sheet.imagePlaygroundGenerationStyle(.illustration, in: styles)
            }
            #else
            sheet.imagePlaygroundGenerationStyle(.illustration, in: styles)
            #endif
        } else {
            self
        }
    }
}

#if compiler(>=6.4)
@available(iOS 27, macOS 27, *)
private extension ImagePlaygroundOptions {
    /// Wide, like the cards, and about places rather than people.
    static var sceneArtwork: ImagePlaygroundOptions {
        var options = ImagePlaygroundOptions()
        options.sizeSpecification = .closest(to: CGSize(width: 1536, height: 1024))
        options.personalization = .disabled
        return options
    }
}
#endif
