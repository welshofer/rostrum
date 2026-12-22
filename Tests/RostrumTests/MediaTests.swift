import Foundation
import Testing
@testable import Rostrum

@Suite struct MediaTests {
    private let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(3.5))
    /// Not a real MP4 — Rostrum never decodes media, it only packages it.
    private let clip = Data("fake mp4 bytes for packaging".utf8)

    private func png() -> Data {
        func be32(_ v: Int) -> [UInt8] {
            [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
        }
        var b: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        b += be32(13); b += Array("IHDR".utf8)
        b += be32(320); b += be32(180); b += [8, 6, 0, 0, 0]; b += be32(0)
        b += be32(0); b += Array("IEND".utf8); b += be32(0)
        return Data(b)
    }

    @Test func videoWiresBothRelationshipsToOnePart() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addMedia(clip, format: .mp4, frame: frame, poster: png())

        let reopened = try Presentation(data: try deck.serializedData())
        let slide = try reopened.slides[0]
        let picture = try #require(slide.shapes.all.first as? Picture)
        #expect(picture.isMedia)
        #expect(!picture.isAudio)
        #expect(picture.mediaData == clip)
        #expect(picture.mediaPart?.uri.value == "/ppt/media/media1.mp4")

        // PowerPoint needs both the legacy link and the modern media rel, and
        // they must point at the same part.
        // Assert the XML's OWN references resolve to the media part — not
        // that two rels built from the same local string are equal, which
        // cannot fail.
        let rels = slide.part.rels
        let nvPr = try #require(picture.element.firstChild(named: "p:nvPicPr")?
            .firstChild(named: "p:nvPr"))
        let linkID = try #require(nvPr.firstChild(named: "a:videoFile")?[attribute: "r:link"])
        let embedID = try #require(nvPr.firstChild(named: "p:extLst")?
            .firstChild(named: "p:ext")?.firstChild(named: "p14:media")?[attribute: "r:embed"])
        #expect(linkID != embedID, "the two references are distinct relationships")
        let linkRel = try #require(rels.relationship(withId: linkID))
        let embedRel = try #require(rels.relationship(withId: embedID))
        #expect(linkRel.type == RelType.video)
        #expect(embedRel.type == RelType.media)
        #expect(linkRel.target == embedRel.target, "both must resolve to the same media part")
        // The poster still has to be a real image relationship.
        #expect(rels.first(ofType: RelType.image) != nil)
        #expect(try reopened.validate().isEmpty)
    }

    @Test func audioUsesTheAudioElementAndRelationship() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addMedia(Data("fake mp3".utf8), format: .mp3, frame: frame)

        let reopened = try Presentation(data: try deck.serializedData())
        let slide = try reopened.slides[0]
        let picture = try #require(slide.shapes.all.first as? Picture)
        #expect(picture.isAudio)
        #expect(picture.isMedia)
        #expect(slide.part.rels.first(ofType: RelType.audio) != nil)
        #expect(slide.part.rels.first(ofType: RelType.video) == nil)

        let nvPr = try #require(picture.element.firstChild(named: "p:nvPicPr")?
            .firstChild(named: "p:nvPr"))
        #expect(nvPr.firstChild(named: "a:audioFile") != nil)
        #expect(nvPr.firstChild(named: "a:videoFile") == nil)
    }

    @Test func mediaRidesOnAnExtensionDefaultNotAnOverride() throws {
        // PowerPoint writes media content types as extension Defaults; an
        // Override alongside is redundant and unlike what it produces.
        let deck = try Presentation()
        try deck.slides[0].shapes.addMedia(clip, format: .mp4, frame: frame)
        #expect(deck.package.contentTypes.defaults["mp4"] == "video/mp4")
        #expect(deck.package.contentTypes.overrides[PackURI("/ppt/media/media1.mp4")] == nil)

        let reopened = try Presentation(data: try deck.serializedData())
        #expect(try reopened.package.contentTypes.contentType(for: PackURI("/ppt/media/media1.mp4"))
                == "video/mp4")
    }

    @Test func aPosterlessClipStillHasABlipFill() throws {
        // p:pic requires a blipFill; without a poster we embed a 1×1
        // transparent PNG rather than emit an invalid shape.
        let deck = try Presentation()
        let picture = try deck.slides[0].shapes.addMedia(clip, format: .mp4, frame: frame)
        let blip = try #require(picture.element.firstChild(named: "p:blipFill")?
            .firstChild(named: "a:blip"))
        let rId = try #require(blip[attribute: "r:embed"])
        #expect(try deck.slides[0].part.rels.relationship(withId: rId)?.type == RelType.image)
        #expect(try deck.validate().isEmpty)
    }

    @Test func severalClipsGetDistinctParts() throws {
        let deck = try Presentation()
        let shapes = try deck.slides[0].shapes
        try shapes.addMedia(clip, format: .mp4, frame: frame)
        try shapes.addMedia(Data("second clip".utf8), format: .mov, frame: frame)
        #expect(deck.package.parts[PackURI("/ppt/media/media1.mp4")] != nil)
        #expect(deck.package.parts[PackURI("/ppt/media/media2.mov")] != nil)
        #expect(deck.package.contentTypes.defaults["mov"] == "video/quicktime")
    }

    @Test func clipNumberingTracksStagedNamesRemovalAndCarriedStreams() throws {
        let original = try ZipReader(data: Presentation().serializedData())
        var zip = ZipWriter()
        for name in original.entryNames { zip.addFile(name: name, data: try original.data(forEntry: name)) }
        zip.addFile(name: "ppt/media/MEDIA7.opaque", data: Data([7]))
        let streams = ["ppt/media/_rels/media8.mp4.rels", "ppt/media/_rels/IMAGE1.PNG.RELS"]
        let payload = Relationships().serialized()
        for name in streams { zip.addFile(name: name, data: payload) }
        let deck = try Presentation(data: zip.finalize())
        let package = deck.package
        let shapes = try deck.slides[0].shapes
        let movie = try shapes.addMedia(clip, format: .mp4, frame: frame)
        #expect(movie.mediaPart?.uri.filename == "media9.mp4")
        #expect(movie.imagePart?.uri.filename == "image2.png")
        let staged = Part(uri: PackURI("/ppt/media/Media21.mov"), contentType: MediaFormat.mov.contentType, blob: Data([21]))
        package.installStagedPart(staged)
        #expect(package.nextClipURI(fileExtension: "wav").filename == "media22.wav")
        package.removePart(at: staged.uri)
        let audio = try shapes.addMedia(Data([10]), format: .wav, frame: frame)
        #expect(audio.mediaPart?.uri.filename == "media10.wav")
        let saved = try ZipReader(data: deck.serializedData())
        for name in streams { #expect(try saved.data(forEntry: name) == payload) }
        let pruned = try Presentation(data: zip.finalize())
        #expect(pruned.package.nextClipURI(fileExtension: "wav").filename == "media8.wav")
        pruned.package.prune()
        #expect(pruned.package.nextClipURI(fileExtension: "wav").filename == "media1.wav")
    }

    @Test func theSameClipEmbeddedTwiceIsStoredOnce() throws {
        let deck = try Presentation()
        let shapes = try deck.slides[0].shapes
        try shapes.addMedia(clip, format: .mp4, frame: frame)
        try shapes.addMedia(clip, format: .mp4, frame: frame)
        let mediaParts = deck.package.parts.keys.filter { $0.value.hasPrefix("/ppt/media/media") }
        #expect(mediaParts.count == 1, "an identical clip must not be stored twice")
    }

    @Test func equalClipBytesWithDifferentTypesDoNotRetypeTheFirstClip() throws {
        let deck = try Presentation()
        let shapes = try deck.slides[0].shapes
        let audio = MediaFormat(fileExtension: "mp4", contentType: "audio/mp4", isAudio: true)
        try shapes.addMedia(clip, format: .mp4, frame: frame)
        try shapes.addMedia(clip, format: audio, frame: frame)
        try shapes.addMedia(clip, format: audio, frame: frame)
        let reopened = try Presentation(data: deck.serializedData())
        let parts = try reopened.slides[0].shapes.all.compactMap { ($0 as? Picture)?.mediaPart }
        try #require(parts.map(\.contentType) == ["video/mp4", "audio/mp4", "audio/mp4"])
        #expect(parts[0].uri != parts[1].uri)
        #expect(parts[1] === parts[2])
        #expect(reopened.package.contentTypes.defaults["mp4"] == "video/mp4")
    }

    @Test func clipsGetTimingNodesSoTheyHavePlayControls() throws {
        // Without a p:timing node naming the shape, PowerPoint renders the
        // clip as a still picture with no controls at all.
        let deck = try Presentation()
        let shapes = try deck.slides[0].shapes
        let video = try shapes.addMedia(clip, format: .mp4, frame: frame)
        let audio = try shapes.addMedia(Data("mp3".utf8), format: .mp3, frame: frame)

        let reopened = try Presentation(data: try deck.serializedData())
        let dom = try reopened.slides[0].part.dom()
        let timing = try #require(dom.firstChild(named: "p:timing"))
        let root = try #require(timing.firstChild(named: "p:tnLst")?.firstChild(named: "p:par")?
            .firstChild(named: "p:cTn"))
        #expect(root[attribute: "nodeType"] == "tmRoot")
        let children = try #require(root.firstChild(named: "p:childTnLst"))
        #expect(children.children(named: "p:video").count == 1)
        #expect(children.children(named: "p:audio").count == 1)

        // Each node must target its own shape by id, or the controls attach
        // to the wrong picture.
        func targetedShapeID(_ node: XML.Element) -> String? {
            node.firstChild(named: "p:cMediaNode")?.firstChild(named: "p:tgtEl")?
                .firstChild(named: "p:spTgt")?[attribute: "spid"]
        }
        let videoID = try #require(video.shapeID).description
        let audioID = try #require(audio.shapeID).description
        #expect(targetedShapeID(children.children(named: "p:video")[0]) == videoID)
        #expect(targetedShapeID(children.children(named: "p:audio")[0]) == audioID)

        // Timing node ids must be unique within the slide.
        let ids = ShapeCollection.timingIDsForTesting(in: timing)
        #expect(Set(ids).count == ids.count, "duplicate p:cTn ids: \(ids)")
        #expect(try reopened.validate().isEmpty)
    }

    @Test func aRejectedPosterLeavesNoOrphanPart() throws {
        // Validation must happen before the package is touched, or a caller
        // that retries ships every failed attempt's clip.
        let deck = try Presentation()
        #expect(throws: RostrumError.self) {
            try deck.slides[0].shapes.addMedia(
                clip, format: .mp4, frame: frame, poster: Data("not an image".utf8))
        }
        #expect(deck.package.parts.keys.filter { $0.value.hasPrefix("/ppt/media/") }.isEmpty)
        #expect(try deck.slides[0].part.rels.all(ofType: RelType.video).isEmpty)
        #expect(try deck.slides[0].part.rels.all(ofType: RelType.media).isEmpty)
    }

    @Test func mediaIsStoredNotDeflated() throws {
        // Re-DEFLATEing an already-compressed container is a full pass over
        // the largest payload in the deck for nothing.
        let deck = try Presentation()
        try deck.slides[0].shapes.addMedia(clip, format: .mp4, frame: frame)
        let reader = try ZipReader(data: try deck.serializedData())
        #expect(try reader.data(forEntry: "ppt/media/media1.mp4") == clip)
    }

    @Test func mediaSurvivesRoundTripByteIdentically() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addMedia(clip, format: .mp4, frame: frame, poster: png())
        let original = try deck.serializedData()
        let reopened = try Presentation(data: original)
        _ = try reopened.slides[0].shapes.all.compactMap { ($0 as? Picture)?.mediaData }
        #expect(try reopened.serializedData() == original)
    }

    @Test func formatLookupByExtension() throws {
        #expect(MediaFormat.forExtension("MP4") == .mp4)
        #expect(MediaFormat.forExtension("wav")?.isAudio == true)
        #expect(MediaFormat.forExtension("xyz") == nil)
    }

    @Test func addMediaIsAtomicCollisionFreeHonorsGroupAndInsertsBeforeExtLst() throws {
        // 1. Corrupt slide XML throws atomically without leaking media/poster parts, rels, or content types.
        let corruptDeck = try Presentation()
        let corruptPart = corruptDeck.package.addPart(
            uri: PackURI("/ppt/slides/slide99.xml"),
            contentType: ContentType.slide,
            blob: Data("<p:sld".utf8)
        )
        let corruptShapes = ShapeCollection(part: corruptPart, package: corruptDeck.package)
        let partsBefore = Set(corruptDeck.package.parts.keys)
        let relsBefore = corruptPart.rels.items
        let mp4Before = corruptDeck.package.contentTypes.defaults["mp4"]
        #expect(throws: RostrumError.self) {
            try corruptShapes.addMedia(clip, format: .mp4, frame: frame, poster: png())
        }
        #expect(Set(corruptDeck.package.parts.keys) == partsBefore)
        #expect(corruptPart.rels.items == relsBefore)
        #expect(corruptDeck.package.contentTypes.defaults["mp4"] == mp4Before)

        // 2. Existing media999999.mp4 + media1000000.mp4 must not be overwritten; allocates media1000001.mp4.
        let collisionDeck = try Presentation()
        let existing999999 = Data("existing-999999".utf8)
        let existing1000000 = Data("existing-1000000".utf8)
        collisionDeck.package.addPart(uri: PackURI("/ppt/media/media999999.mp4"), contentType: MediaFormat.mp4.contentType, blob: existing999999)
        collisionDeck.package.addPart(uri: PackURI("/ppt/media/media1000000.mp4"), contentType: MediaFormat.mp4.contentType, blob: existing1000000)
        let added = try collisionDeck.slides[0].shapes.addMedia(Data("brand-new-clip".utf8), format: .mp4, frame: frame)
        #expect(collisionDeck.package.parts[PackURI("/ppt/media/media1000000.mp4")]?.blob == existing1000000)
        #expect(added.mediaPart?.uri == PackURI("/ppt/media/media1000001.mp4"))

        // 3. p:pic must be inserted before trailing p:extLst in p:spTree, and group.contents.addMedia targets p:grpSp.
        let layoutDeck = try Presentation()
        let slide = try layoutDeck.slides[0]
        let spTree = try Slide.spTree(of: slide.part)
        spTree.appendElement(XML.Element("p:extLst", children: [
            .element(XML.Element("p:ext", attributes: [("uri", "{12345678-1234-1234-1234-1234567890AB}")]))
        ]))
        _ = try slide.shapes.addMedia(clip, format: .mp4, frame: frame)
        let topNames = spTree.childElements.map(\.name)
        let picIndex = try #require(topNames.lastIndex(of: "p:pic"))
        let extLstIndex = try #require(topNames.firstIndex(of: "p:extLst"))
        #expect(picIndex < extLstIndex)

        let topCountBeforeGroup = slide.shapes.count
        let group = try slide.shapes.addGroup(frame)
        #expect(slide.shapes.count == topCountBeforeGroup + 1)
        let groupedMedia = try group.contents.addMedia(Data("grouped-clip".utf8), format: .mp4, frame: frame)
        #expect(slide.shapes.count == topCountBeforeGroup + 1)
        #expect(group.contents.count == 1)
        #expect(group.element.children(named: "p:pic").contains { $0 === groupedMedia.element })
    }

    @Test func addMediaValidatesFormatAndFrameAvoidsM112AndTimingIDCollisionsOrdersTimingAndRejectsExternalMediaPart() throws {
        // 1. Invalid fileExtension (traversal/punctuation/empty/reserved OPC), invalid contentType, and invalid frame throw atomically.
        for badFormat in [
            MediaFormat(fileExtension: "", contentType: "video/mp4", isAudio: false),
            MediaFormat(fileExtension: "../evil", contentType: "video/mp4", isAudio: false),
            MediaFormat(fileExtension: "mp4/x", contentType: "video/mp4", isAudio: false),
            MediaFormat(fileExtension: ".mp4", contentType: "video/mp4", isAudio: false),
            MediaFormat(fileExtension: "rels", contentType: "video/mp4", isAudio: false),
            MediaFormat(fileExtension: "RELS", contentType: "video/mp4", isAudio: false),
            MediaFormat(fileExtension: "xml", contentType: "video/mp4", isAudio: false),
            MediaFormat(fileExtension: "XML", contentType: "video/mp4", isAudio: false),
            MediaFormat(fileExtension: "mp4", contentType: "video/mp4\" injected=\"1", isAudio: false),
            MediaFormat(fileExtension: "mp4", contentType: "not-a-mime", isAudio: false),
        ] {
            let deck = try Presentation()
            let before = try deck.serializedData()
            #expect(throws: RostrumError.self) {
                try deck.slides[0].shapes.addMedia(clip, format: badFormat, frame: frame)
            }
            #expect(try deck.serializedData() == before)
        }
        for badFrame in [
            Rect(x: .zero, y: .zero, width: .zero, height: .inches(1)),
            Rect(x: .zero, y: .zero, width: EMU(-100), height: .inches(1)),
            Rect(x: EMU(Int.max), y: .zero, width: .inches(1), height: .inches(1)),
        ] {
            let deck = try Presentation()
            let before = try deck.serializedData()
            #expect(throws: RostrumError.self) {
                try deck.slides[0].shapes.addMedia(clip, format: .mp4, frame: badFrame)
            }
            #expect(try deck.serializedData() == before)
        }

        // 2. Uppercase /ppt/media/Media1.mp4 must not suffer an M1.12 case collision.
        let caseDeck = try Presentation()
        caseDeck.package.addPart(
            uri: PackURI("/ppt/media/Media1.mp4"),
            contentType: MediaFormat.mp4.contentType,
            blob: Data("existing-upper".utf8)
        )
        let added = try caseDeck.slides[0].shapes.addMedia(Data("new-lower".utf8), format: .mp4, frame: frame)
        let mediaURIs = caseDeck.package.parts.keys.filter { $0.value.lowercased().hasPrefix("/ppt/media/media") }
        #expect(mediaURIs.count == 2)
        #expect(Set(mediaURIs.map { $0.value.lowercased() }).count == 2, "M1.12 case collision with Media1.mp4")
        #expect(added.mediaPart?.uri.value.lowercased() != "/ppt/media/media1.mp4")

        // 3. Existing p:cTn@id = UInt32.max (drawingElementID.upperBound) must not be duplicated, and p:tnLst/p:childTnLst maintain schema order.
        let timingDeck = try Presentation()
        let timingSlide = try timingDeck.slides[0]
        let slideDOM = try timingSlide.part.dom()
        slideDOM.appendElement(try XML.parse(Data("""
        <p:timing><p:bldLst/><p:extLst/></p:timing>
        """.utf8)))
        timingSlide.part.markDirty()
        _ = try timingDeck.slides[0].shapes.addMedia(Data("first-clip".utf8), format: .mp4, frame: frame)
        let timing = try #require(slideDOM.firstChild(named: "p:timing"))
        let timingChildren = timing.childElements.map(\.name)
        let tnIdx = try #require(timingChildren.firstIndex(of: "p:tnLst"))
        let bldIdx = try #require(timingChildren.firstIndex(of: "p:bldLst"))
        #expect(tnIdx < bldIdx, "p:tnLst must precede p:bldLst")

        // Inject drawingElementID.upperBound timing ID and a p:subTnLst on tmRoot (removing childTnLst first to test insertion order).
        let rootCTn = try #require(timing.firstChild(named: "p:tnLst")?.firstChild(named: "p:par")?.firstChild(named: "p:cTn"))
        rootCTn.removeChildren(named: "p:childTnLst")
        rootCTn.appendElement(XML.Element("p:subTnLst", children: [
            .element(XML.Element("p:par", children: [
                .element(XML.Element("p:cTn", attributes: [("id", String(OOXMLBounds.drawingElementID.upperBound))]))
            ]))
        ]))
        _ = try timingDeck.slides[0].shapes.addMedia(Data("second-clip".utf8), format: .mp4, frame: frame)
        let rootChildren = rootCTn.childElements.map(\.name)
        let childTnIdx = try #require(rootChildren.firstIndex(of: "p:childTnLst"))
        let subTnIdx = try #require(rootChildren.firstIndex(of: "p:subTnLst"))
        #expect(childTnIdx < subTnIdx, "p:childTnLst must precede p:subTnLst")
        let ids = ShapeCollection.timingIDsForTesting(in: timing)
        #expect(Set(ids).count == ids.count, "p:cTn@id must never duplicate drawingElementID.upperBound: \(ids)")

        // 4. External media relationship must cause Picture.mediaPart to return nil even if target matches an internal path.
        let extDeck = try Presentation()
        let pic = try extDeck.slides[0].shapes.addMedia(clip, format: .mp4, frame: frame)
        let slidePart = try extDeck.slides[0].part
        let updatedRels = slidePart.rels.items.map { rel -> Relationship in
            if rel.type == RelType.video {
                return Relationship(rId: rel.rId, type: rel.type, target: rel.target, isExternal: true)
            }
            return rel
        }
        slidePart.rels.setItems(updatedRels)
        #expect(pic.mediaPart == nil, "external media relationship must not resolve to an internal part")
    }
}

/// What PowerPoint actually writes for a video, measured against what Rostrum
/// writes — with `Fixtures/RealDecks/MovieAndComments.pptx` as the oracle.
///
/// Rostrum's media timing was built from the spec and never checked against a
/// real file. Now that one is in the corpus, the difference is measurable, and
/// pinning it is what stops "Rostrum writes PowerPoint's timing" from quietly
/// becoming true-sounding. It is a documented subset, and this says by how much.
@Suite struct MediaTimingGroundTruthTests {
    private static let realDeck: URL? = {
        guard let base = Bundle.module.resourceURL?
            .appendingPathComponent("Fixtures/RealDecks/MovieAndComments.pptx") else { return nil }
        return FileManager.default.fileExists(atPath: base.path) ? base : nil
    }()

    /// Every `p:timing` subtree in a deck, flattened to its XML text.
    private func timingXML(of deck: Presentation) throws -> String {
        var out = ""
        for index in 0..<deck.slides.count {
            let dom = try deck.slides[index].part.dom()
            guard let timing = dom.firstChild(named: "p:timing") else { continue }
            out += String(decoding: XML.document(timing), as: UTF8.self)
        }
        return out
    }

    @Test(.enabled(if: realDeck != nil))
    func powerPointDrivesAVideoWithMoreThanACMediaNode() throws {
        let deck = try Presentation(data: try Data(contentsOf: Self.realDeck!))
        let timing = try timingXML(of: deck)

        // The part Rostrum also writes.
        #expect(timing.contains("<p:video>"))
        #expect(timing.contains("<p:cMediaNode"))

        // The parts it does not. PowerPoint drives click-to-play from a
        // `mainSeq` effect issuing `playFrom(0.0)` at the clip, and makes a
        // click on the clip toggle pause via a second, interactive sequence.
        #expect(timing.contains("nodeType=\"mainSeq\""))
        #expect(timing.contains("playFrom(0.0)"))
        #expect(timing.contains("nodeType=\"interactiveSeq\""))
        #expect(timing.contains("togglePause"))
        #expect(timing.contains("presetClass=\"mediacall\""))

        // Native media nodes do not carry an invented onStopped end event.
        #expect(!timing.contains("onStopped"))
    }

    @Test func rostrumWritesTheMediaNodeAndNotTheEffectSequences() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addMedia(
            Data("clip".utf8), format: .mp4,
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(3.5)))
        let timing = try timingXML(of: deck)

        // What we do write: the node that gives the clip transport controls.
        #expect(timing.contains("<p:video>"))
        #expect(timing.contains("<p:cMediaNode"))
        #expect(timing.contains("nodeType=\"tmRoot\""))

        // What we deliberately do not, pending a PowerPoint check. Change these
        // to `contains` in the same commit that starts emitting them — not
        // before, and not to make something else pass.
        #expect(!timing.contains("mainSeq"))
        #expect(!timing.contains("playFrom"))
        #expect(!timing.contains("interactiveSeq"))
        #expect(!timing.contains("togglePause"))

        // Match native media nodes: no invented end condition and no invalid
        // event token that causes PowerPoint to repair the presentation.
        #expect(!timing.contains("onStopped"))
        #expect(!timing.contains("endCondLst"))
    }

    @Test func authoredAudioAndVideoMediaNodesMatchNativeOracleAfterReopen() throws {
        let nativeURL = try #require(Self.realDeck)
        let native = try Presentation(data: Data(contentsOf: nativeURL))
        func mediaNodes(_ root: XML.Element) -> [XML.Element] {
            (root.name == "p:cMediaNode" ? [root] : []) + root.childElements.flatMap(mediaNodes)
        }
        let reference = try #require(mediaNodes(native.slides[1].part.dom()).first)
        func normalized(_ node: XML.Element) throws -> Data {
            let copy = try XML.parse(XML.document(node))
            copy.firstChild(named: "p:cTn")?[attribute: "id"] = "1"
            copy.firstChild(named: "p:tgtEl")?.firstChild(named: "p:spTgt")?[attribute: "spid"] = "1"
            return XML.document(copy)
        }
        let deck = try Presentation()
        let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(3), height: .inches(2))
        try deck.slides[0].shapes.addMedia(Data("video".utf8), format: .mp4, frame: frame)
        try deck.slides[0].shapes.addMedia(Data("audio".utf8), format: .wav, frame: frame)
        let bytes = try deck.serializedData()
        let reopened = try Presentation(data: bytes)
        let nodes = try mediaNodes(reopened.slides[0].part.dom())
        #expect(nodes.count == 2)
        for node in nodes {
            #expect(try normalized(node) == normalized(reference))
        }
        let targets = nodes.compactMap { $0.firstChild(named: "p:tgtEl")?.firstChild(named: "p:spTgt")?[attribute: "spid"] }
        #expect(Set(targets).count == 2)
        #expect(try reopened.serializedData() == bytes)
    }

}
