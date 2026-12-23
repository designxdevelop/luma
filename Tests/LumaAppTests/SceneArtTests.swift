import ImageIO
import SwiftUI
import Testing
import LumaCore
@testable import LumaUI

@MainActor struct SceneArtTests {
    private func scene(_ commands: CapabilityCommand...) -> LightScene {
        LightScene(name: "Test", steps: commands.map { SceneStep(deviceID: "lamp", command: $0) })
    }

    /// The demo scenes are the two in the design, so their artwork keeps the colors it was drawn in.
    @Test func demoScenesMatchTheDesign() throws {
        let scenes = HomeStore(demo: true, screenSyncDefaults: nil, folder: testFolder()).home.scenes
        let evening = try #require(scenes.first { $0.name == "Evening unwind" })
        let focus = try #require(scenes.first { $0.name == "Focus time" })
        #expect(Landscape(symbol: evening.symbol) == .dunes)
        #expect(Landscape(symbol: focus.symbol) == .peaks)
        let dunes = Scenery.dunes.palette(tints: evening.artTints), peaks = Scenery.peaks.palette(tints: focus.artTints)
        #expect(dunes.sky == 0xED8964 && dunes.ground == [0xB55046, 0x803D41, 0x502D38, 0x33232F])
        #expect(peaks.sky == 0x98BFB6 && peaks.ground == [0x5B928A, 0x346864, 0x214C48, 0x153C39, 0x102E2B])
    }

    @Test func artworkTakesTheScenesColors() {
        #expect(scene(.power(true), .brightness(35)).artTints.isEmpty)
        #expect(scene(.rgb(0xFFFFFF), .kelvin(4000)).artTints.isEmpty) // neutral
        #expect(scene(.rgb(0x0A84FF), .rgb(0x0A84FF), .rgb(0xFF3B30), .rgb(0x34C759)).artTints == [0x0A84FF, 0xFF3B30])
        #expect(scene(.kelvin(2700)).artTints != scene(.kelvin(6500)).artTints)
        for landscape in Landscape.allCases {
            let own = landscape.scenery.palette(tints: []), blue = landscape.scenery.palette(tints: [0x2040FF])
            #expect(own.sky != blue.sky && own.ground != blue.ground)
        }
        #expect(Landscape(symbol: "a.symbol.from.another.version") == .dunes)
    }

    /// A poster's name is white and sits on the two nearest hills.
    @Test func whiteTextReadsOnEveryColor() {
        for landscape in Landscape.allCases {
            for red in stride(from: 0, through: 255, by: 51) {
                for green in stride(from: 0, through: 255, by: 51) {
                    for blue in stride(from: 0, through: 255, by: 51) {
                        let color = red << 16 | green << 8 | blue
                        for hill in landscape.scenery.palette(tints: [color, color ^ 0xFFFFFF]).ground.suffix(2) {
                            #expect(1.05 / (luminance(hill) + 0.05) >= 4.5, "\(landscape) tinted \(color)")
                        }
                    }
                }
            }
        }
    }

    @Test func whiteTextReadsOnAWhitePicture() {
        let gray = Int(255 * (1 - PictureShade.opacity))
        #expect(1.05 / (luminance(gray << 16 | gray << 8 | gray) + 0.05) >= 4.5)
    }

    /// A picture made for a scene stays with it across launches until it is removed.
    @Test func artworkIsKeptPerScene() throws {
        let folder = testFolder(), scene = UUID(), file = folder.appending(path: "new.png")
        // Starts as a demo because a real home reads the Keychain.
        func launch() -> HomeStore { let store = HomeStore(demo: true, screenSyncDefaults: nil, folder: folder); store.demo = false; return store }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let context = try #require(CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let picture = try #require(context.makeImage()), output = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(output, picture, nil)
        #expect(CGImageDestinationFinalize(output))

        let store = launch()
        #expect(store.artwork(for: scene) == nil)
        try store.saveArtwork(from: file, for: scene)
        #expect(store.artwork(for: scene)?.width == 8 && store.artwork(for: UUID()) == nil)
        #expect(launch().artwork(for: scene)?.width == 8)

        try Data("not a picture".utf8).write(to: file)
        #expect(throws: LumaError.self) { try store.saveArtwork(from: file, for: scene) }
        #expect(launch().artwork(for: scene) != nil) // the old one is still there

        store.removeArtwork(for: scene)
        #expect(store.artwork(for: scene) == nil && launch().artwork(for: scene) == nil)
    }

    @Test func everyHillReachesTheBottomEdge() {
        for landscape in Landscape.allCases {
            for case .ground(_, let path) in landscape.scenery.layers {
                #expect(Path(svg: path).contains(CGPoint(x: 90, y: 124)), "\(landscape)")
            }
        }
    }
}
