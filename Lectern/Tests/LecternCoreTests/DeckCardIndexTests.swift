import Foundation
import Testing
import Rostrum
@testable import LecternCore

/// Concurrency deduplication, parse-gate capping, and waiter cancellation for `DeckCardIndex`.
@Suite(.timeLimit(.minutes(5))) struct DeckCardIndexTests {
    private func tempDir() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("deckcardindex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func deck(_ name: String, in dir: URL) -> DeckFile {
        DeckFile(
            url: dir.appendingPathComponent("\(name).pptx"),
            name: name,
            modified: Date(timeIntervalSince1970: 1_700_000_000),
            byteCount: 1024
        )
    }

    /// Pure-async build coordinator using CheckedContinuations so tests never
    /// block cooperative threads even on 2-core CI runners.
    private actor BuildProbe {
        enum Event: Sendable, Equatable {
            case queued, joined, returned(DeckCard?)
        }

        nonisolated let events = AsyncStream<Event>.makeStream()
        private var counts: [String: Int] = [:]
        private var active = 0
        private var maxActive = 0
        private let gatedNames: Set<String>
        private let expectedStarts: Int
        private var startedNames: Set<String> = []
        private let starts = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
        private var released = false
        private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

        init(gatedNames: Set<String> = [], expectedStarts: Int = 0) {
            self.gatedNames = gatedNames
            self.expectedStarts = expectedStarts
        }

        nonisolated func index(in directory: URL) -> DeckCardIndex {
            DeckCardIndex(directory: directory, onRegistration: { [events] count in
                if count == 2 { events.continuation.yield(.joined) }
            }, onParseQueued: { [events] in
                events.continuation.yield(.queued)
            }, build: { await self.build($0) })
        }

        nonisolated func request(_ file: DeckFile, in index: DeckCardIndex) -> Task<DeckCard?, Never> {
            Task {
                let result = await index.card(for: file)
                events.continuation.yield(.returned(result))
                return result
            }
        }

        func build(_ url: URL) async -> DeckCard? {
            let name = url.deletingPathExtension().lastPathComponent
            counts[name, default: 0] += 1
            active += 1
            if active > maxActive { maxActive = active }
            if gatedNames.contains(name) {
                startedNames.insert(name)
                if startedNames.count >= expectedStarts {
                    starts.continuation.yield(())
                    starts.continuation.finish()
                }
                if !released {
                    await withCheckedContinuation { continuation in
                        if released {
                            continuation.resume()
                        } else {
                            releaseWaiters.append(continuation)
                        }
                    }
                }
            }
            active -= 1
            return DeckCard(slideCount: name.count)
        }

        func waitForGatedStarts() async {
            if startedNames.count >= expectedStarts { return }
            var iterator = starts.stream.makeAsyncIterator()
            _ = await iterator.next()
            #expect(startedNames.count >= expectedStarts)
        }

        func releaseAll() {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }

        func count(for name: String) -> Int {
            counts[name, default: 0]
        }

        var peakConcurrency: Int {
            maxActive
        }
    }

    @Test(arguments: [true, false])
    func diskHitDoesNotWaitBehindTwoActiveParses(diskHit: Bool) async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let probe = BuildProbe(gatedNames: ["A", "B"], expectedStarts: 2)
        let index = probe.index(in: dir)
        let a = deck("A", in: dir), b = deck("B", in: dir), cached = deck("cached", in: dir)
        let card = DeckCard(slideCount: 17)
        if diskHit { DeckCardIndex.write(card, key: DeckCardIndex.key(for: cached), in: dir) }
        async let first = index.card(for: a)
        async let second = index.card(for: b)
        await probe.waitForGatedStarts()
        // A miss must queue while both slots are held. A hit must return
        // without ever entering that queue, regardless of runner load.
        var events = probe.events.stream.makeAsyncIterator()
        let third = probe.request(cached, in: index)
        let outcome = await events.next()
        #expect(outcome == (diskHit ? .returned(card) : .queued))
        await probe.releaseAll()
        let result = await third.value
        if diskHit {
            #expect(result == card)
            #expect(await probe.count(for: "cached") == 0)
        } else {
            #expect(result == DeckCard(slideCount: cached.name.count))
            #expect(await probe.count(for: "cached") == 1)
        }
        #expect(await probe.peakConcurrency == 2)
        _ = await (first, second)
    }

    @Test func concurrentCallersCoalesceEvenWhenParseSlotsAreBusy() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let probe = BuildProbe(gatedNames: ["A", "B"], expectedStarts: 2)
        let index = probe.index(in: dir)
        var events = probe.events.stream.makeAsyncIterator()

        let deckA = deck("A", in: dir)
        let deckB = deck("B", in: dir)
        let deckC = deck("C", in: dir)

        let taskA = Task { await index.card(for: deckA) }
        let taskB = Task { await index.card(for: deckB) }
        await probe.waitForGatedStarts()

        // Both parse slots are occupied by A and B. Queue two concurrent
        // callers for C; they must share one in-flight parse rather than both
        // queuing independent builds behind acquire().
        let taskC1 = probe.request(deckC, in: index)
        #expect(await events.next() == .queued)
        let taskC2 = probe.request(deckC, in: index)
        #expect(await events.next() == .joined)

        await probe.releaseAll()
        let (_, _, cardC1, cardC2) = await (taskA.value, taskB.value, taskC1.value, taskC2.value)

        #expect(cardC1 == DeckCard(slideCount: 1))
        #expect(cardC2 == DeckCard(slideCount: 1))
        #expect(await probe.count(for: "C") == 1)
        #expect(await probe.peakConcurrency <= 2)
    }

    @Test func cancelledWaiterReturnsPromptlyWithoutParsingWhenSlotOpens() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let probe = BuildProbe(gatedNames: ["A", "B"], expectedStarts: 2)
        let index = probe.index(in: dir)
        var events = probe.events.stream.makeAsyncIterator()

        let deckA = deck("A", in: dir)
        let deckB = deck("B", in: dir)
        let deckD = deck("D", in: dir)

        let taskA = Task { await index.card(for: deckA) }
        let taskB = Task { await index.card(for: deckB) }
        await probe.waitForGatedStarts()

        let taskD = probe.request(deckD, in: index)
        #expect(await events.next() == .queued)
        taskD.cancel()

        // Must complete *before* A and B release their parse slots.
        #expect(await events.next() == .returned(nil))

        await probe.releaseAll()
        #expect(await taskD.value == nil)
        _ = await (taskA.value, taskB.value)
        #expect(await probe.count(for: "D") == 0)
    }

    @Test func cancellingOneSharedCallerPreservesRemainingCaller() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let probe = BuildProbe(gatedNames: ["A", "B"], expectedStarts: 2)
        let index = probe.index(in: dir)
        var events = probe.events.stream.makeAsyncIterator()

        let deckA = deck("A", in: dir)
        let deckB = deck("B", in: dir)
        let deckE = deck("E", in: dir)

        let taskA = Task { await index.card(for: deckA) }
        let taskB = Task { await index.card(for: deckB) }
        await probe.waitForGatedStarts()

        let taskE1 = probe.request(deckE, in: index)
        #expect(await events.next() == .queued)
        let taskE2 = probe.request(deckE, in: index)
        #expect(await events.next() == .joined)
        taskE1.cancel()
        #expect(await events.next() == .returned(nil))

        await probe.releaseAll()
        let (_, _, cardE1, cardE2) = await (taskA.value, taskB.value, taskE1.value, taskE2.value)

        #expect(cardE1 == nil)
        #expect(cardE2 == DeckCard(slideCount: 1))
        #expect(await probe.count(for: "E") == 1)
    }

    @Test func removeAllDrainsQueuedWaitersAndPreventsStaleDiskWrites() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let probe = BuildProbe(gatedNames: ["A", "B"], expectedStarts: 2)
        let index = probe.index(in: dir)
        var events = probe.events.stream.makeAsyncIterator()

        let deckA = deck("A", in: dir)
        let deckB = deck("B", in: dir)
        let deckF = deck("F", in: dir)

        let taskA = Task { await index.card(for: deckA) }
        let taskB = Task { await index.card(for: deckB) }
        await probe.waitForGatedStarts()

        let taskF = probe.request(deckF, in: index)
        #expect(await events.next() == .queued)

        await index.removeAll()
        // Queued waiter F should unblock immediately with nil and never build.
        #expect(await events.next() == .returned(nil))

        await probe.releaseAll()
        #expect(await taskF.value == nil)
        _ = await (taskA.value, taskB.value)
        #expect(await probe.count(for: "F") == 0)
        // Stale builds A and B must not recreate the cleared cache directory.
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func buildResolvesOfficeDocumentRelationshipAndNamespaceVariants() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }

        func writeZip(_ name: String, entries: [(String, String)]) throws -> URL {
            var writer = ZipWriter()
            for (entryName, xml) in entries {
                writer.addFile(name: entryName, data: Data(xml.utf8))
            }
            let url = dir.appendingPathComponent(name)
            try writer.finalize().write(to: url)
            return url
        }

        // Case 1: non-standard presentation part via _rels/.rels + default namespace (no p: prefix).
        let defaultNS = try writeZip("default-ns.pptx", entries: [
            ("_rels/.rels", """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="\(RelType.officeDocument)" Target="custom/deck.xml"/>
            </Relationships>
            """),
            ("custom/deck.xml", """
            <presentation xmlns="http://schemas.openxmlformats.org/presentationml/2006/main">
              <sldIdLst>
                <sldId id="256"/><sldId id="257"/><sldId id="258"/>
              </sldIdLst>
            </presentation>
            """),
        ])
        #expect(DeckCardIndex.build(from: defaultNS) == DeckCard(slideCount: 3))

        // Case 2: _rels/.rels overrides decoy ppt/presentation.xml, supports percent-decoded
        // fallback target, and counts aliased namespace prefix (pml:).
        let aliasedPrefix = try writeZip("aliased-prefix.pptx", entries: [
            ("_rels/.rels", """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="\(RelType.officeDocument)" Target="/custom/slides%20main.xml"/>
            </Relationships>
            """),
            ("ppt/presentation.xml", """
            <p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
              <p:sldIdLst/>
            </p:presentation>
            """),
            ("custom/slides main.xml", """
            <pml:presentation xmlns:pml="http://schemas.openxmlformats.org/presentationml/2006/main">
              <pml:sldIdLst>
                <pml:sldId id="256"/><pml:sldId id="257"/>
              </pml:sldIdLst>
            </pml:presentation>
            """),
        ])
        #expect(DeckCardIndex.build(from: aliasedPrefix) == DeckCard(slideCount: 2))

        // Case 3: fallback without _rels/.rels still reads standard ppt/presentation.xml.
        let fallback = try writeZip("fallback.pptx", entries: [
            ("ppt/presentation.xml", """
            <p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
              <p:sldIdLst><p:sldId id="256"/></p:sldIdLst>
            </p:presentation>
            """),
        ])
        #expect(DeckCardIndex.build(from: fallback) == DeckCard(slideCount: 1))
    }

    @Test(arguments: ["http://schemas.openxmlformats.org/presentationml/2006/main",
                      "http://purl.oclc.org/ooxml/presentationml/main"])
    func cardCountsOnlyDirectSlotsInThePresentationNamespace(namespace: String) async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = deck("Scoped", in: dir)
        let xml = """
        <p:presentation xmlns:p="\(namespace)" xmlns:f="urn:foreign">
          <f:sldIdLst><f:sldId/></f:sldIdLst>
          <sldIdLst xmlns="\(namespace)">
            <sldId/><sldId xmlns="urn:foreign"/><p:sldId/>
            <p:sldId xmlns:p="urn:foreign"/><f:sldId xmlns:f="\(namespace)"/>
            <f:other><sldId/></f:other>
          </sldIdLst>
        </p:presentation>
        """
        var writer = ZipWriter()
        writer.addFile(name: "ppt/presentation.xml", data: Data(xml.utf8))
        let bytes = try writer.finalize()
        try bytes.write(to: file.url)
        let oldSeed = "\(file.url.path)|\(file.byteCount)|\(file.modified.timeIntervalSince1970)"
        DeckCardIndex.write(DeckCard(slideCount: 1), key: String(DeckCardIndex.fnv1a(oldSeed), radix: 16), in: dir)
        let expected = DeckCard(slideCount: 3)
        #expect(await DeckCardIndex(directory: dir).card(for: file) == expected)
        #expect(DeckCardIndex.read(key: DeckCardIndex.key(for: file), in: dir) == expected)
        #expect(try Data(contentsOf: file.url) == bytes)
    }

    @Test func unsupportedOrAmbiguousCardIsNotAnEmptyPresentation() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = deck("Input", in: dir)
        let ns = "http://schemas.openxmlformats.org/presentationml/2006/main"
        func card(_ xml: String) throws -> DeckCard? {
            var writer = ZipWriter()
            writer.addFile(name: "ppt/presentation.xml", data: Data(xml.utf8))
            try writer.finalize().write(to: file.url)
            return DeckCardIndex.build(from: file.url)
        }
        #expect(try card("<presentation xmlns=\"\(ns)\"/>") == DeckCard(slideCount: 0))
        #expect(try card("<presentation xmlns=\"urn:foreign\"><sldIdLst><sldId/></sldIdLst></presentation>") == nil)
        #expect(try card("<document xmlns=\"\(ns)\"><sldIdLst/></document>") == nil)
        #expect(try card("<presentation xmlns=\"\(ns)\"><sldIdLst/><sldIdLst/></presentation>") == nil)
    }

    @Test func cancelledMemoryHitReturnsNilWithoutDiscardingTheCard() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let probe = BuildProbe()
        let index = DeckCardIndex(directory: dir, build: { await probe.build($0) })
        let file = deck("Cached", in: dir)
        let expected = DeckCard(slideCount: 6)
        #expect(await index.card(for: file) == expected)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await index.card(for: file)
        }
        #expect(await cancelled.value == nil)
        #expect(await index.card(for: file) == expected)
        #expect(await probe.count(for: "Cached") == 1)
    }

    @Test func cancellingOneSharedCallerReturnsNilImmediatelyWhileOtherCallerWaits() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let probe = BuildProbe(gatedNames: ["G"], expectedStarts: 1)
        let registrations = AsyncStream<Int>.makeStream()
        let index = DeckCardIndex(directory: dir,
            onRegistration: { registrations.continuation.yield($0) }, build: { await probe.build($0) })
        let deckG = deck("G", in: dir)

        enum Outcome { case returned(DeckCard?), timedOut, cancelled }
        // Capture the first event at its source. An extra task waiting for
        // task1.value can lose the race even after the request has returned.
        let race = AsyncStream<Outcome>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let task1 = Task {
            let card = await index.card(for: deckG)
            race.continuation.yield(.returned(card))
        }
        await probe.waitForGatedStarts()
        var registration = registrations.stream.makeAsyncIterator()
        #expect(await registration.next() == 1)
        let task2 = Task { await index.card(for: deckG) }
        #expect(await registration.next() == 2)

        task1.cancel()
        let timeout = Task {
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
                race.continuation.yield(.timedOut)
            } catch {
                race.continuation.yield(.cancelled)
            }
        }
        var results = race.stream.makeAsyncIterator()
        let outcome = await results.next()
        timeout.cancel()
        await timeout.value
        switch outcome {
        case .returned(let card):
            #expect(card == nil)
        case .timedOut:
            Issue.record("Cancelled coalesced caller hung waiting for another caller's in-flight parse")
        case .cancelled, nil:
            Issue.record("Unexpected cancellation of timeout task before caller returned")
        }

        await probe.releaseAll()
        let card2 = await task2.value
        _ = await task1.value
        #expect(card2 == DeckCard(slideCount: 1))
        #expect(await probe.count(for: "G") == 1)
    }
}
