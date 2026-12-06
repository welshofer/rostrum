import Foundation
import Testing
@testable import Rostrum

/// Header-only image fixtures: the sniffer and packaging layers never decode
/// pixel data, so crafted headers suffice for unit tests.
private enum Fixture {
    /// Minimal PNG: signature + IHDR(40×30) + pHYs(144 dpi) + IEND-ish tail.
    static var png: Data {
        // Built with one append per field: long `[UInt8] + … + …` chains make
        // Swift's type-checker time out on some toolchains (overloaded `+`).
        var b: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        b += be32(13); b += Array("IHDR".utf8); b += be32(40); b += be32(30)
        b += [8, 6, 0, 0, 0]; b += be32(0)
        let ppm = Int((144.0 / 0.0254).rounded())  // 144 dpi in px/meter
        b += be32(9); b += Array("pHYs".utf8); b += be32(ppm); b += be32(ppm); b += [1]; b += be32(0)
        b += be32(0); b += Array("IEND".utf8); b += be32(0)
        return Data(b)
    }

    /// Minimal JPEG: SOI + JFIF APP0 (96 dpi) + SOF0 (64×48) + EOI.
    static var jpeg: Data {
        var b: [UInt8] = [0xFF, 0xD8]
        b += [0xFF, 0xE0, 0x00, 0x10]; b += Array("JFIF\0".utf8); b += [1, 1, 1, 0, 96, 0, 96, 0, 0]
        b += [0xFF, 0xC0, 0x00, 0x0B, 8]; b += be16(48); b += be16(64); b += [1]
        b += [0xFF, 0xD9]
        return Data(b)
    }

    static var gif: Data {
        Data(Array("GIF89a".utf8) + [10, 0, 20, 0, 0, 0, 0])
    }

    private static func be32(_ v: Int) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }
    private static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
}

@Suite struct ImageSnifferTests {
    @Test func pngWithDPI() {
        let info = ImageSniffer.sniff(Fixture.png)
        #expect(info?.format == .png)
        #expect(info?.pixelWidth == 40 && info?.pixelHeight == 30)
        #expect(abs((info?.dpiX ?? 0) - 144) < 1)
        // 40 px at 144 dpi = 0.2778in.
        #expect(abs((info?.nativeSize.width.inches ?? 0) - 40.0 / 144.0) < 0.01)
    }

    @Test func jpegWithJFIFDensity() {
        let info = ImageSniffer.sniff(Fixture.jpeg)
        #expect(info?.format == .jpeg)
        #expect(info?.pixelWidth == 64 && info?.pixelHeight == 48)
        #expect(info?.dpiX == 96)
    }

    @Test func gifAndGarbage() {
        #expect(ImageSniffer.sniff(Fixture.gif)?.format == .gif)
        #expect(ImageSniffer.sniff(Fixture.gif)?.pixelWidth == 10)
        #expect(ImageSniffer.sniff(Data([1, 2, 3, 4])) == nil)
        #expect(ImageSniffer.sniff(Data()) == nil)
    }

    @Test func largeHeadersRepeatedJPEGFFAndSignedBMPDPI() throws {
        func be16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func be32(_ v: Int) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: UInt32) -> [UInt8] {
            [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }

        // 1. JPEG with >64 KiB APP2 segments, TEM standalone marker (0x01), and repeated 0xFF fill bytes before SOF0.
        var jpeg: [UInt8] = [0xFF, 0xD8]
        jpeg += [0xFF, 0xE0, 0x00, 0x10]
        jpeg += Array("JFIF\0".utf8)
        jpeg += [1, 1, 1, 0, 150, 0, 150, 0, 0]
        let pad40k = [UInt8](repeating: 0x11, count: 40_000)
        for _ in 0..<2 {
            jpeg += [0xFF, 0xE2]
            jpeg += be16(40_002)
            jpeg += pad40k
        }
        jpeg += [0xFF, 0x01] // standalone TEM marker
        jpeg += [0xFF, 0xFF, 0xFF, 0xC0, 0x00, 0x0B, 8]
        jpeg += be16(240)
        jpeg += be16(320)
        jpeg += [1, 1, 0x11, 0, 0xFF, 0xD9]
        let jpegInfo = try #require(ImageSniffer.sniff(Data(jpeg)))
        #expect(jpegInfo.format == .jpeg)
        #expect(jpegInfo.pixelWidth == 320 && jpegInfo.pixelHeight == 240)
        #expect(jpegInfo.dpiX == 150 && jpegInfo.dpiY == 150)

        // JPEG hitting SOS before SOF must return nil cleanly.
        let sosBeforeSOF = Data([0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x04, 0x00, 0x00, 0xFF, 0xC0, 0x00, 0x0B, 8, 0, 10, 0, 10, 1])
        #expect(ImageSniffer.sniff(sosBeforeSOF) == nil)

        // 2. TIFF whose IFD sits past 64 KiB (at byte offset 70_000).
        let ifdOffset = 70_000
        var tiff = [UInt8](repeating: 0, count: ifdOffset + 2 + 2 * 12)
        tiff[0] = 0x49; tiff[1] = 0x49; tiff[2] = 0x2A; tiff[3] = 0x00
        tiff.replaceSubrange(4..<8, with: le32(UInt32(ifdOffset)))
        tiff.replaceSubrange(ifdOffset..<(ifdOffset + 2), with: le16(2))
        // Entry 0: tag 256 (ImageWidth), type 4 (LONG), count 1, value 640
        var entry0: [UInt8] = []
        entry0 += le16(256); entry0 += le16(4); entry0 += le32(1); entry0 += le32(640)
        let e0 = ifdOffset + 2
        tiff.replaceSubrange(e0..<(e0 + 12), with: entry0)
        // Entry 1: tag 257 (ImageLength), type 3 (SHORT), count 1, value 480
        var entry1: [UInt8] = []
        entry1 += le16(257); entry1 += le16(3); entry1 += le32(1); entry1 += le16(480); entry1 += [0, 0]
        let e1 = e0 + 12
        tiff.replaceSubrange(e1..<(e1 + 12), with: entry1)
        let tiffInfo = try #require(ImageSniffer.sniff(Data(tiff)))
        #expect(tiffInfo.format == .tiff)
        #expect(tiffInfo.pixelWidth == 640 && tiffInfo.pixelHeight == 480)

        // 3. BMP with signed negative DPI (-1 = 0xFFFFFFFF) falls back to 72 DPI with positive nativeSize.
        var negBMP = [UInt8](repeating: 0, count: 54)
        negBMP[0] = 0x42; negBMP[1] = 0x4D
        negBMP.replaceSubrange(14..<18, with: le32(40)) // BITMAPINFOHEADER
        negBMP.replaceSubrange(18..<22, with: le32(100))
        negBMP.replaceSubrange(22..<26, with: le32(50))
        negBMP.replaceSubrange(38..<42, with: le32(UInt32(bitPattern: Int32(-1))))
        negBMP.replaceSubrange(42..<46, with: le32(UInt32(bitPattern: Int32(-1))))
        let negBMPInfo = try #require(ImageSniffer.sniff(Data(negBMP)))
        #expect(negBMPInfo.format == .bmp)
        #expect(negBMPInfo.pixelWidth == 100 && negBMPInfo.pixelHeight == 50)
        #expect(negBMPInfo.dpiX == 72 && negBMPInfo.dpiY == 72)
        #expect(negBMPInfo.nativeSize.width > .zero && negBMPInfo.nativeSize.height > .zero)

        // Control: BMP with valid positive DPI (~96 DPI = 3780 px/m) still computes ~96 DPI.
        var posBMP = negBMP
        posBMP.replaceSubrange(38..<42, with: le32(3780))
        posBMP.replaceSubrange(42..<46, with: le32(3780))
        let posBMPInfo = try #require(ImageSniffer.sniff(Data(posBMP)))
        #expect(abs(posBMPInfo.dpiX - 96.0) < 0.5 && abs(posBMPInfo.dpiY - 96.0) < 0.5)

        // 4. PNG with pHYs chunk located past 64 KiB after a 70 KiB iCCP chunk.
        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        png += be32(13); png += Array("IHDR".utf8); png += be32(40); png += be32(30)
        png += [8, 6, 0, 0, 0]; png += be32(0)
        png += be32(70_000); png += Array("iCCP".utf8)
        png += [UInt8](repeating: 0, count: 70_000); png += be32(0)
        let ppm144 = Int((144.0 / 0.0254).rounded())
        png += be32(9); png += Array("pHYs".utf8); png += be32(ppm144); png += be32(ppm144)
        png += [1]; png += be32(0)
        png += be32(0); png += Array("IEND".utf8); png += be32(0)
        let pngInfo = try #require(ImageSniffer.sniff(Data(png)))
        #expect(pngInfo.format == .png)
        #expect(abs(pngInfo.dpiX - 144.0) < 1.0 && abs(pngInfo.dpiY - 144.0) < 1.0)
    }
}

@Suite struct PictureTests {
    @Test func addPictureCreatesMediaPartAndRel() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addPicture(
            Fixture.png,
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(3)))

        let reopened = try Presentation(data: try deck.serializedData())
        let media = reopened.package.parts.keys.filter { $0.value.hasPrefix("/ppt/media/") }
        #expect(media == [PackURI("/ppt/media/image1.png")])
        #expect(try reopened.package.part(at: media[0]).blob == Fixture.png)

        let pic = try reopened.slides[0].spTree().children(named: "p:pic")[0]
        let embed = pic.firstChild(named: "p:blipFill")?
            .firstChild(named: "a:blip")?[attribute: "r:embed"]
        #expect(embed != nil)
        #expect(try reopened.slides[0].part.rels.relationship(withId: embed!)?.type == RelType.image)
    }

    @Test func identicalBytesDeduplicate() throws {
        let deck = try Presentation()
        try deck.slides.add()
        try deck.slides[0].shapes.addPicture(Fixture.png, x: .zero, y: .zero)
        try deck.slides[1].shapes.addPicture(Fixture.png, x: .inches(1), y: .inches(1))
        try deck.slides[1].shapes.addPicture(Fixture.jpeg, x: .inches(2), y: .inches(2))

        let media = deck.package.parts.keys.filter { $0.value.hasPrefix("/ppt/media/") }
        #expect(media.count == 2)  // one png (shared), one jpeg
    }

    @Test func naturalSizeUsesDPI() throws {
        let deck = try Presentation()
        let pic = try deck.slides[0].shapes.addPicture(Fixture.png, x: .zero, y: .zero)
        #expect(abs(pic.frame.width.inches - 40.0 / 144.0) < 0.01)
        #expect(abs(pic.frame.height.inches - 30.0 / 144.0) < 0.01)
    }

    @Test func fillModeCropsToCoverWithoutBleed() throws {
        let deck = try Presentation()
        // 40×30 PNG (aspect 1.333) into a 16:9 frame (1.778): image is
        // relatively taller, so it crops top & bottom, none left/right.
        let frame = Rect(x: .zero, y: .zero, width: .inches(13.333), height: .inches(7.5))
        let shape = try deck.slides[0].shapes.addPicture(Fixture.png, frame: frame, fit: .fill)
        // Shape stays exactly on the frame — no off-slide bleed.
        #expect(shape.frame.width == frame.width && shape.frame.height == frame.height)
        #expect(shape.frame.x == .zero && shape.frame.y == .zero)

        let srcRect = shape.element.firstChild(named: "p:blipFill")!.firstChild(named: "a:srcRect")!
        #expect(srcRect[attribute: "l"] == "0" && srcRect[attribute: "r"] == "0")
        // vertical crop each side = (1 - (40/30)/(13.333/7.5))/2 ≈ 0.125 → 12500.
        let t = Int(srcRect[attribute: "t"]!)!
        #expect(abs(t - 12500) <= 50)
        #expect(srcRect[attribute: "b"] == srcRect[attribute: "t"])
    }

    @Test func stretchModeWritesNoSrcRect() throws {
        let deck = try Presentation()
        let shape = try deck.slides[0].shapes.addPicture(
            Fixture.jpeg, frame: Rect(x: .zero, y: .zero, width: .inches(4), height: .inches(3)))
        #expect(shape.element.firstChild(named: "p:blipFill")?.firstChild(named: "a:srcRect") == nil)
    }

    @Test func contentTypesUseExtensionDefault() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addPicture(Fixture.png, x: .zero, y: .zero)
        let serialized = String(decoding: deck.package.contentTypes.serialized(), as: UTF8.self)
        #expect(serialized.contains("Extension=\"png\""))
        #expect(!serialized.contains("Override PartName=\"/ppt/media/"))
    }

    @Test func nonFinitePictureEffectsAndTiledImageFillsDoNotTrap() throws {
        let deck = try Presentation()
        let pic = try deck.slides[0].shapes.addPicture(Fixture.png, x: .zero, y: .zero)

        // Opacity: NaN clears cleanly; ±infinity clamps to 0.0...1.0.
        pic.setOpacity(0.5)
        #expect(pic.opacity == 0.5)
        pic.setOpacity(.nan)
        #expect(pic.opacity == nil)
        pic.setOpacity(.infinity)
        #expect(pic.opacity == 1.0)
        pic.setOpacity(-.infinity)
        #expect(pic.opacity == 0.0)

        // Bi-level threshold: NaN clears cleanly; ±infinity clamps to 0.0...1.0.
        pic.setBiLevel(threshold: 0.25)
        #expect(pic.biLevelThreshold == 0.25)
        pic.setBiLevel(threshold: .nan)
        #expect(pic.biLevelThreshold == nil)
        pic.setBiLevel(threshold: .infinity)
        #expect(pic.biLevelThreshold == 1.0)
        pic.setBiLevel(threshold: -.infinity)
        #expect(pic.biLevelThreshold == 0.0)

        // Brightness/contrast: NaN maps to neutral 0; ±infinity clamps to -1.0...1.0.
        pic.setBrightnessContrast(brightness: .nan, contrast: .nan)
        #expect(pic.luminanceEffect == nil)
        pic.setBrightnessContrast(brightness: .nan, contrast: 0.5)
        #expect(pic.luminanceEffect?.brightness == 0.0)
        #expect(pic.luminanceEffect?.contrast == 0.5)
        pic.setBrightnessContrast(brightness: .infinity, contrast: -.infinity)
        #expect(pic.luminanceEffect?.brightness == 1.0)
        #expect(pic.luminanceEffect?.contrast == -1.0)

        // Tiled image fill scale: NaN defaults to native 1.0 (100000); extreme values clamp safely.
        func tileScale(_ scale: Double) throws -> (String?, String?) {
            let blip = Fill.blipFill(rId: "rId1", fit: .tile(scale: scale))
            let tile = try #require(blip.firstChild(named: "a:tile"))
            return (tile[attribute: "sx"], tile[attribute: "sy"])
        }
        #expect(try tileScale(.nan) == ("100000", "100000"))
        #expect(try tileScale(.infinity) == ("1000000000", "1000000000"))
        #expect(try tileScale(.greatestFiniteMagnitude) == ("1000000000", "1000000000"))
        #expect(try tileScale(-.infinity) == ("1", "1"))
        #expect(try tileScale(-.greatestFiniteMagnitude) == ("1", "1"))
        #expect(try tileScale(0.0) == ("1", "1"))
        #expect(try tileScale(-5.0) == ("1", "1"))
        #expect(try tileScale(2.0) == ("200000", "200000"))

        _ = try deck.serializedData()
    }

    @Test func picturePartsAvoidM112CollisionsAndExtremeCoverCropNeverBecomesDegenerate() throws {
        // 1. Uppercase /ppt/media/Image1.png and /ppt/media/Image1.svg must not suffer M1.12 case collisions.
        let deck = try Presentation()
        deck.package.addPart(
            uri: PackURI("/ppt/media/Image1.png"),
            contentType: ContentType.png,
            blob: Data("existing-upper-png".utf8)
        )
        deck.package.addPart(
            uri: PackURI("/ppt/media/Image1.svg"),
            contentType: ContentType.svg,
            blob: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"/>".utf8)
        )
        _ = try deck.slides[0].shapes.addPicture(
            Fixture.png,
            frame: Rect(x: .zero, y: .zero, width: .inches(2), height: .inches(2))
        )
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\"><rect width=\"24\" height=\"24\"/></svg>".utf8)
        _ = try deck.slides[0].shapes.addSVGPicture(
            svg,
            frame: Rect(x: .inches(2), y: .zero, width: .inches(2), height: .inches(2))
        )
        let mediaURIs = deck.package.parts.keys.filter { $0.value.lowercased().hasPrefix("/ppt/media/image") }
        #expect(Set(mediaURIs.map { $0.value.lowercased() }).count == mediaURIs.count, "M1.12 case collision in /ppt/media/image*")
        #expect(try Presentation(data: try deck.serializedData()).validate().isEmpty)

        // 2. Extreme aspect ratios under fit: .fill must never emit degenerate l+r >= 100000 or t+b >= 100000.
        let cropDeck = try Presentation()
        let widePic = try cropDeck.slides[0].shapes.addPicture(
            Fixture.png,
            frame: Rect(x: .zero, y: .zero, width: EMU(10_000_000), height: EMU(100)),
            fit: .fill
        )
        let wideRect = try #require(widePic.element.firstChild(named: "p:blipFill")?.firstChild(named: "a:srcRect"))
        let t = try #require(wideRect[attribute: "t"].flatMap(Int.init))
        let b = try #require(wideRect[attribute: "b"].flatMap(Int.init))
        #expect(t + b < 100_000, "top+bottom cover crop must remain < 100000, got \(t)+\(b)")
        #expect(PictureCrop.read(wideRect).valid)

        let tallPic = try cropDeck.slides[0].shapes.addPicture(
            Fixture.png,
            frame: Rect(x: .zero, y: .zero, width: EMU(100), height: EMU(10_000_000)),
            fit: .fill
        )
        let tallRect = try #require(tallPic.element.firstChild(named: "p:blipFill")?.firstChild(named: "a:srcRect"))
        let l = try #require(tallRect[attribute: "l"].flatMap(Int.init))
        let r = try #require(tallRect[attribute: "r"].flatMap(Int.init))
        #expect(l + r < 100_000, "left+right cover crop must remain < 100000, got \(l)+\(r)")
        #expect(PictureCrop.read(tallRect).valid)
    }
}
