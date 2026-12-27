import AppKit
import SwiftUI
import Testing
import WebKit
import LecternCore
@testable import Lectern

@Suite struct SlideViewerTests {
    /// Slide 3 failed to render; slide 4 is not in the deck's previews at all.
    private let records = [
        SlidePreviewRecord(number: 2, title: "Two", svg: PreviewGeometryTests.svg(height: 360)),
        SlidePreviewRecord(number: 3, title: "Three", svg: nil),
        SlidePreviewRecord(number: 5, title: "Five", svg: PreviewGeometryTests.svg(height: 361)),
    ]

    @Test func opensOnTheSlidesOwnNumberAndStopsAtBothEnds() throws {
        var position = try #require(SlideViewerPosition(records: records, opening: 3))
        #expect(position.record.title == "Three" && !position.isFirst && !position.isLast)
        position.move(by: 1)
        #expect(position.record.number == 5 && position.isLast)
        position.move(by: 1)
        #expect(position.record.number == 5)
        position.move(by: -3)
        #expect(position.record.number == 2 && position.isFirst)
        #expect(SlideViewerPosition(records: records, opening: 4) == nil)
    }

    @Test func theViewerFitsTheScreenItOpensOn() {
        for screen in [CGSize(width: 1470, height: 920), CGSize(width: 2560, height: 1410), CGSize(width: 1080, height: 1890)] {
            for ratio in [16.0 / 9, 4.0 / 3, 3.0 / 4, 4] {
                let size = SlideViewer.idealSize(aspectRatio: ratio, screen: screen)
                #expect(size.width <= screen.width && size.height <= screen.height, "\(ratio) on \(screen)")
                #expect(size.width >= SlideViewer.minimumSize.width && size.height >= SlideViewer.minimumSize.height)
            }
        }
        // Well past the third of a wide window that a thumbnail gets.
        #expect(SlideViewer.idealSize(aspectRatio: 16 / 9, screen: CGSize(width: 2560, height: 1410)).width > 1_800)
    }

    /// The real sheet, because AppKit decides how big one is.
    @MainActor
    @Test func choosingAThumbnailOpensALargeSheetThatClosesWithItsDeck() async throws {
        let deck = ShownDeck()
        deck.records = records
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 500),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ShownDeckView(deck: deck))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        func wait(_ done: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(10)
            while !done(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
        }
        try await Task.sleep(for: .milliseconds(300))

        // The middle of the first of three thumbnails.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 150, y: 400), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await wait { window.attachedSheet != nil }
        let sheet = try #require(window.attachedSheet)
        let screen = try #require(NSScreen.main).visibleFrame.size
        let ideal = SlideViewer.idealSize(aspectRatio: records[0].geometry.aspectRatio, screen: screen)
        try await wait { abs(sheet.frame.width - ideal.width) < 2 }
        #expect(abs(sheet.frame.width - ideal.width) < 2 && abs(sheet.frame.height - ideal.height) < 2, "\(sheet.frame.size), wanted \(ideal)")

        deck.records = [records[0]]
        try await wait { window.attachedSheet == nil }
        #expect(window.attachedSheet == nil)
    }

    /// A slide shown larger covers the recovery screen on a phone. The unsaved
    /// preview must outlive that, and must not outlive the screen.
    @Test func recoveryFilesLastAsLongAsTheirOwner() async throws {
        var scratch: RecoveryScratch? = try RecoveryScratch()
        let url = try #require(scratch?.url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        scratch = nil
        let limit = ContinuousClock.now + .seconds(10)
        while FileManager.default.fileExists(atPath: url.path), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// The arrow keys reach the viewer without the slide having keyboard focus.
    @MainActor
    @Test func arrowKeysShowTheNeighbouringSlide() async throws {
        let position = try #require(SlideViewerPosition(records: records, opening: 2))
        let host = NSHostingView(rootView: SlideViewer(position: position, total: 5).frame(width: 900, height: 640)
            .background(Color.white).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func shown() -> String? {
            func webView(_ view: NSView) -> WKWebView? {
                (view as? WKWebView) ?? view.subviews.lazy.compactMap(webView).first
            }
            return (webView(host)?.navigationDelegate as? SlidePreview.Coordinator)?.loaded
        }
        func press(_ key: Int, _ code: UInt16) throws {
            let characters = String(UnicodeScalar(key)!)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            #expect(window.performKeyEquivalent(with: event))
        }
        func wait(for record: SlidePreviewRecord) async throws {
            let limit = ContinuousClock.now + .seconds(5)
            while shown() != record.displaySVG, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
            #expect(shown() == record.displaySVG)
        }
        try await wait(for: records[0])
        try press(NSRightArrowFunctionKey, 124)
        try await wait(for: records[1])   // the failed slide shows its message
        try press(NSRightArrowFunctionKey, 124)
        try await wait(for: records[2])
        try press(NSLeftArrowFunctionKey, 123)
        try await wait(for: records[1])

        if let directory = ProcessInfo.processInfo.environment["LECTERN_AUDIT_OUTPUT"] {
            try press(NSLeftArrowFunctionKey, 123)
            try await wait(for: records[0])
            try await Task.sleep(for: .seconds(1))
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("slide-viewer.png"))
        }
    }
}

@MainActor @Observable private final class ShownDeck { var records: [SlidePreviewRecord] = [] }

private struct ShownDeckView: View {
    let deck: ShownDeck
    var body: some View { SlideContactSheet(records: deck.records, total: 5).frame(width: 900, height: 500)
        .environment(\.colorScheme, .light) }
}
