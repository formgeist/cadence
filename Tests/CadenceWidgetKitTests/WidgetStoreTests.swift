import CoreGraphics
import Foundation
import Testing
@testable import CadenceWidgetKit

@Suite("Widget store")
struct WidgetStoreTests {

    private func store() -> WidgetStore {
        WidgetStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetStoreTests-\(UUID().uuidString)"))
    }

    private func snapshot(playing: Bool = true, elapsed: TimeInterval = 30,
                          at: Date = Date(timeIntervalSince1970: 1_000)) -> NowPlayingSnapshot {
        NowPlayingSnapshot(trackID: "t1", title: "Take Cover", artist: "Acceptance", album: "Phantoms",
                           isPlaying: playing, elapsed: elapsed, at: at, duration: 166)
    }

    @Test("A snapshot reads back as written")
    func roundTrip() {
        let store = store()
        #expect(store.read() == nil)
        var written = snapshot()
        written.coverID = "c1"
        written.coverLuminance = 0.2
        store.write(written)
        #expect(store.read() == written)
    }

    @Test("A snapshot from an older app, without isIdle, still reads")
    func olderSnapshot() throws {
        let store = store()
        let json = #"{"trackID":"t1","title":"T","artist":"A","album":"B","isPlaying":false,"elapsed":3,"at":1000,"duration":60}"#
        try Data(json.utf8).write(to: store.directory.appendingPathComponent("now-playing.json"))
        #expect(store.read()?.isIdle == nil)
    }

    @Test("Elapsed time runs on while playing and stops while paused, within the track")
    func extrapolation() {
        let at = Date(timeIntervalSince1970: 1_000)
        #expect(snapshot(at: at).elapsed(at: at.addingTimeInterval(10)) == 40)
        #expect(snapshot(playing: false, at: at).elapsed(at: at.addingTimeInterval(10)) == 30)
        #expect(snapshot(at: at).elapsed(at: at.addingTimeInterval(1_000)) == 166)
        #expect(snapshot(at: at).startDate == at.addingTimeInterval(-30))
    }

    @Test("There is no cover for a snapshot that names none")
    func coverNeedsID() {
        let store = store()
        store.writeCover(Data([1, 2, 3]))
        var named = snapshot()
        #expect(store.cover(for: named) == nil)
        named.coverID = "c1"
        #expect(store.cover(for: named) == Data([1, 2, 3]))
    }

    @Test("A pending command is taken once, and only while recent")
    func pending() {
        let store = store()
        let now = Date(timeIntervalSince1970: 5_000)
        store.setPending(.next, at: now)
        #expect(store.takePending(now: now.addingTimeInterval(2)) == .next)
        #expect(store.takePending(now: now.addingTimeInterval(2)) == nil)

        store.setPending(.togglePlayPause, at: now)
        #expect(store.takePending(now: now.addingTimeInterval(60)) == nil)
    }

    @Test("Notification names belong to one app")
    func names() {
        let installed = WidgetCommand.togglePlayPause.notificationName(appBundleID: "com.formgeist.cadence")
        let test = WidgetCommand.togglePlayPause.notificationName(appBundleID: "com.formgeist.cadence.widgettest")
        #expect(installed != test)
        #expect(installed.rawValue == "com.formgeist.cadence.widget.togglePlayPause")
    }

    @Test("Pale covers get a stronger scrim than dark ones")
    func scrim() throws {
        let dark = try #require(CoverTone.luminance(of: image(gray: 0.1)))
        let pale = try #require(CoverTone.luminance(of: image(gray: 0.95)))
        #expect(dark < 0.05)
        #expect(pale > 0.8)
        #expect(CoverTone.scrim(forLuminance: pale).opacity > CoverTone.scrim(forLuminance: dark).opacity)
    }

    private func image(gray: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return context.makeImage()!
    }
}
