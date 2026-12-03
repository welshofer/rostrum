import Foundation

/// Metadata sniffed from image bytes — enough to size a picture shape
/// naturally without decoding pixels.
public struct ImageInfo: Hashable, Sendable {
    public enum Format: String, Sendable {
        case png, jpeg, gif, tiff, bmp, webp

        public var fileExtension: String { rawValue }
        public var contentType: String {
            switch self {
            case .png: return ContentType.png
            case .jpeg: return ContentType.jpeg
            case .gif: return ContentType.gif
            case .tiff: return ContentType.tiff
            case .bmp: return ContentType.bmp
            case .webp: return ContentType.webp
            }
        }
    }

    public let format: Format
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Dots per inch; 72 when the file doesn't say.
    public let dpiX: Double
    public let dpiY: Double

    /// The image's natural size on a slide (pixels ÷ dpi).
    public var nativeSize: (width: EMU, height: EMU) {
        (.inches(Double(pixelWidth) / dpiX), .inches(Double(pixelHeight) / dpiY))
    }
}

/// Pure-Swift header parsing for PNG, JPEG, GIF, TIFF, BMP, and WebP.
public enum ImageSniffer {
    public static func sniff(_ data: Data) -> ImageInfo? {
        data.withUnsafeBytes { bytes in
            if let png = sniffPNG(bytes) { return png }
            if let jpeg = sniffJPEG(bytes) { return jpeg }
            if let gif = sniffGIF(bytes) { return gif }
            if let tiff = sniffTIFF(bytes) { return tiff }
            if let bmp = sniffBMP(bytes) { return bmp }
            if let webp = sniffWebP(bytes) { return webp }
            return nil
        }
    }

    // MARK: - PNG

    private static func sniffPNG(_ b: UnsafeRawBufferPointer) -> ImageInfo? {
        guard b.count >= 33,
              matches4(b, at: 0, 0x89, 0x50, 0x4E, 0x47),
              matches4(b, at: 4, 0x0D, 0x0A, 0x1A, 0x0A) else { return nil }
        // First chunk must be IHDR: length(4) type(4)="IHDR" width(4) height(4).
        guard matches4(b, at: 12, 0x49, 0x48, 0x44, 0x52) else { return nil }
        guard let width = Int(exactly: beU32(b, 16)),
              let height = Int(exactly: beU32(b, 20)),
              width > 0, height > 0 else { return nil }

        // Optional pHYs chunk: pixels per meter when unit specifier == 1.
        var dpiX = 72.0, dpiY = 72.0
        var offset = 8
        var chunks = 0
        while offset <= b.count - 12, chunks < 4096 {
            chunks += 1
            guard let length = Int(exactly: beU32(b, offset)), length >= 0 else { break }
            // pHYs
            if matches4(b, at: offset + 4, 0x70, 0x48, 0x59, 0x73),
               length >= 9, offset <= b.count - 17 {
                let ppmX = beU32(b, offset + 8), ppmY = beU32(b, offset + 12)
                if b[offset + 16] == 1, ppmX > 0, ppmY > 0 {
                    dpiX = Double(ppmX) * 0.0254
                    dpiY = Double(ppmY) * 0.0254
                }
                break
            }
            // IDAT or IEND
            if matches4(b, at: offset + 4, 0x49, 0x44, 0x41, 0x54)
                || matches4(b, at: offset + 4, 0x49, 0x45, 0x4E, 0x44) {
                break
            }
            guard length <= b.count - 12 - offset else { break }
            offset += 12 + length
        }
        return ImageInfo(format: .png, pixelWidth: width, pixelHeight: height, dpiX: dpiX, dpiY: dpiY)
    }

    // MARK: - JPEG

    private static func sniffJPEG(_ b: UnsafeRawBufferPointer) -> ImageInfo? {
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var dpiX = 72.0, dpiY = 72.0
        var offset = 2
        var segments = 0
        while offset < b.count, segments < 4096 {
            guard b[offset] == 0xFF else { return nil }
            var fillBytes = 0
            while offset < b.count, b[offset] == 0xFF {
                offset += 1
                fillBytes += 1
                if fillBytes > 4096 { return nil }
            }
            guard offset < b.count else { return nil }
            let marker = b[offset]
            offset += 1
            segments += 1
            if marker == 0x00 { return nil }
            // Standalone markers with no payload length: SOI, TEM, RST0–RST7.
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { continue }
            // EOI or SOS before any SOF frame header.
            if marker == 0xD9 || marker == 0xDA { return nil }
            guard offset <= b.count - 2 else { return nil }
            let length = Int(b[offset]) << 8 | Int(b[offset + 1])
            guard length >= 2 else { return nil }
            // JFIF APP0: density fields.
            if marker == 0xE0, length >= 14, offset <= b.count - 14,
               matches4(b, at: offset + 2, 0x4A, 0x46, 0x49, 0x46),
               b[offset + 6] == 0x00 {
                let units = b[offset + 9]
                let dx = Double(Int(b[offset + 10]) << 8 | Int(b[offset + 11]))
                let dy = Double(Int(b[offset + 12]) << 8 | Int(b[offset + 13]))
                if units == 1, dx > 0, dy > 0 { dpiX = dx; dpiY = dy }
                if units == 2, dx > 0, dy > 0 { dpiX = dx * 2.54; dpiY = dy * 2.54 }
            }
            // SOF markers carry dimensions (all C0-CF except C4/C8/CC).
            if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
                guard length >= 7, offset <= b.count - 7 else { return nil }
                let height = Int(b[offset + 3]) << 8 | Int(b[offset + 4])
                let width = Int(b[offset + 5]) << 8 | Int(b[offset + 6])
                guard width > 0, height > 0 else { return nil }
                return ImageInfo(format: .jpeg, pixelWidth: width, pixelHeight: height, dpiX: dpiX, dpiY: dpiY)
            }
            guard length <= b.count - offset else { return nil }
            offset += length
        }
        return nil
    }

    // MARK: - GIF

    private static func sniffGIF(_ b: UnsafeRawBufferPointer) -> ImageInfo? {
        guard b.count >= 10, matches4(b, at: 0, 0x47, 0x49, 0x46, 0x38) else { return nil }
        let width = Int(b[6]) | Int(b[7]) << 8
        let height = Int(b[8]) | Int(b[9]) << 8
        guard width > 0, height > 0 else { return nil }
        return ImageInfo(format: .gif, pixelWidth: width, pixelHeight: height, dpiX: 72, dpiY: 72)
    }

    // MARK: - TIFF

    private static func sniffTIFF(_ b: UnsafeRawBufferPointer) -> ImageInfo? {
        guard b.count >= 8 else { return nil }
        let littleEndian: Bool
        if matches4(b, at: 0, 0x49, 0x49, 0x2A, 0x00) {
            littleEndian = true
        } else if matches4(b, at: 0, 0x4D, 0x4D, 0x00, 0x2A) {
            littleEndian = false
        } else {
            return nil
        }
        func u16(_ offset: Int) -> Int {
            littleEndian ? (Int(b[offset]) | Int(b[offset + 1]) << 8) : (Int(b[offset]) << 8 | Int(b[offset + 1]))
        }
        func u32(_ offset: Int) -> UInt32 {
            littleEndian ? leU32(b, offset) : beU32(b, offset)
        }
        guard let ifdOffset = Int(exactly: u32(4)),
              ifdOffset >= 8, ifdOffset <= b.count - 2 else { return nil }
        let entryCount = u16(ifdOffset)
        guard entryCount > 0, entryCount <= 4096 else { return nil }
        var width = 0
        var height = 0
        for i in 0..<entryCount {
            let entryOffset = ifdOffset + 2 + i * 12
            guard entryOffset <= b.count - 12 else { break }
            let tag = u16(entryOffset)
            let fieldType = u16(entryOffset + 2)
            let value: Int
            switch fieldType {
            case 3: value = u16(entryOffset + 8) // SHORT
            case 4:
                guard let longVal = Int(exactly: u32(entryOffset + 8)) else { continue }
                value = longVal // LONG
            default: continue
            }
            if tag == 256 { width = value }
            else if tag == 257 { height = value }
        }
        guard width > 0, height > 0 else { return nil }
        return ImageInfo(format: .tiff, pixelWidth: width, pixelHeight: height, dpiX: 72, dpiY: 72)
    }

    // MARK: - BMP

    private static func sniffBMP(_ b: UnsafeRawBufferPointer) -> ImageInfo? {
        guard b.count >= 26, b[0] == 0x42, b[1] == 0x4D else { return nil }
        let dibSize = leU32(b, 14)
        let width: Int
        let height: Int
        var dpiX = 72.0
        var dpiY = 72.0
        if dibSize == 12 {
            width = Int(b[18]) | Int(b[19]) << 8
            height = Int(b[20]) | Int(b[21]) << 8
        } else if dibSize >= 16 {
            let rawW = Int32(bitPattern: leU32(b, 18))
            let rawH = Int32(bitPattern: leU32(b, 22))
            guard rawW > 0, rawH != 0, rawH != Int32.min else { return nil }
            width = Int(rawW)
            height = Int(abs(rawH))
            if dibSize >= 40, b.count >= 46 {
                let ppmX = Int32(bitPattern: leU32(b, 38))
                let ppmY = Int32(bitPattern: leU32(b, 42))
                if ppmX > 0, ppmY > 0 {
                    dpiX = Double(ppmX) * 0.0254
                    dpiY = Double(ppmY) * 0.0254
                }
            }
        } else {
            return nil
        }
        guard width > 0, height > 0 else { return nil }
        return ImageInfo(format: .bmp, pixelWidth: width, pixelHeight: height, dpiX: dpiX, dpiY: dpiY)
    }

    // MARK: - WebP

    private static func sniffWebP(_ b: UnsafeRawBufferPointer) -> ImageInfo? {
        guard b.count >= 25,
              matches4(b, at: 0, 0x52, 0x49, 0x46, 0x46),   // RIFF
              matches4(b, at: 8, 0x57, 0x45, 0x42, 0x50) else { return nil }  // WEBP
        let width: Int
        let height: Int
        if matches4(b, at: 12, 0x56, 0x50, 0x38, 0x20) {        // VP8
            guard b.count >= 30, b[23] == 0x9D, b[24] == 0x01, b[25] == 0x2A else { return nil }
            width = (Int(b[26]) | Int(b[27]) << 8) & 0x3FFF
            height = (Int(b[28]) | Int(b[29]) << 8) & 0x3FFF
        } else if matches4(b, at: 12, 0x56, 0x50, 0x38, 0x4C) { // VP8L
            guard b.count >= 25, b[20] == 0x2F else { return nil }
            let bits = leU32(b, 21)
            width = Int(bits & 0x3FFF) + 1
            height = Int((bits >> 14) & 0x3FFF) + 1
        } else if matches4(b, at: 12, 0x56, 0x50, 0x38, 0x58) { // VP8X
            guard b.count >= 30 else { return nil }
            width = (Int(b[24]) | Int(b[25]) << 8 | Int(b[26]) << 16) + 1
            height = (Int(b[27]) | Int(b[28]) << 8 | Int(b[29]) << 16) + 1
        } else {
            return nil
        }
        guard width > 0, height > 0 else { return nil }
        return ImageInfo(format: .webp, pixelWidth: width, pixelHeight: height, dpiX: 72, dpiY: 72)
    }

    private static func matches4(
        _ b: UnsafeRawBufferPointer, at offset: Int,
        _ c0: UInt8, _ c1: UInt8, _ c2: UInt8, _ c3: UInt8
    ) -> Bool {
        b[offset] == c0 && b[offset + 1] == c1 && b[offset + 2] == c2 && b[offset + 3] == c3
    }

    private static func beU32(_ b: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
        UInt32(b[offset]) << 24 | UInt32(b[offset + 1]) << 16 | UInt32(b[offset + 2]) << 8 | UInt32(b[offset + 3])
    }

    private static func leU32(_ b: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
        UInt32(b[offset]) | UInt32(b[offset + 1]) << 8 | UInt32(b[offset + 2]) << 16 | UInt32(b[offset + 3]) << 24
    }
}
