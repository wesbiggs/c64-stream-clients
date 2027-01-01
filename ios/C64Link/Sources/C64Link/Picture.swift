import Foundation

/// One picture as the devices send it: a color number, 0 to 15, for each pixel.
public struct Picture: Equatable {
    public static let width = 384
    public static let ntscHeight = 240
    public static let palHeight = 272

    public var height: Int
    /// `width * height` color numbers.
    public var pixels: [UInt8]

    public init(height: Int, pixels: [UInt8]) {
        self.height = height
        self.pixels = pixels
    }

    public var isPAL: Bool { height > Self.ntscHeight }
}

/// Puts the packets of the Ultimate's video stream together. Stream servers send the same format.
///
/// 12 bytes of header, low bytes first: packet number, picture number, line (bit 15: the last packet of the
/// picture), pixels per line, lines per packet, bits per pixel, encoding. Then four lines of 4-bit pixels, the
/// left one in the low half. Lines that get lost keep what the picture before had there.
public final class PictureAssembler {
    public static let packetSize = 780
    private static let linesPerPacket = 4

    private var pixels = [UInt8](repeating: 0, count: Picture.width * Picture.palHeight)
    private var height = Picture.ntscHeight
    private var current: UInt16?
    private var fresh = false
    private let onPicture: (Picture) -> Void

    public init(onPicture: @escaping (Picture) -> Void) { self.onPicture = onPicture }

    /// Returns whether it was a video packet.
    @discardableResult
    public func add(_ packet: UnsafeRawBufferPointer) -> Bool {
        func word(_ at: Int) -> UInt16 { UInt16(packet[at]) | UInt16(packet[at + 1]) << 8 }
        guard packet.count == Self.packetSize, word(6) == Picture.width, packet[8] == Self.linesPerPacket,
              packet[9] == 4, word(10) == 0 else { return false }
        let number = word(2), line = Int(word(4) & 0x7FFF), isLast = word(4) & 0x8000 != 0
        guard line + Self.linesPerPacket <= Picture.palHeight else { return false }

        if let current, number != current {
            // A packet that was overtaken by the next picture. A big step back is a stream that began again.
            if (-8 ..< 0).contains(Int16(bitPattern: number &- current)) { return true }
            if fresh { emit() } // its last packet was lost
        }
        current = number
        fresh = true

        pixels.withUnsafeMutableBufferPointer { to in
            var out = line * Picture.width
            for i in 12 ..< Self.packetSize {
                to[out] = packet[i] & 15
                to[out + 1] = packet[i] >> 4
                out += 2
            }
        }
        if isLast {
            height = line + Self.linesPerPacket <= Picture.ntscHeight ? Picture.ntscHeight : Picture.palHeight
            emit()
        }
        return true
    }

    private func emit() {
        fresh = false
        onPicture(Picture(height: height, pixels: Array(pixels[..<(Picture.width * height)])))
    }
}

/// The colors to show the 16 color numbers in, as 0xRRGGBB.
public struct Palette: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let colors: [UInt32]

    /// The first is the default.
    public static let all = [
        Palette(id: "ultimate", name: "C64 Ultimate", colors: [
            0x000000, 0xF7F7F7, 0x8D2F34, 0x6AD4CD, 0x9835A4, 0x4CB442, 0x2C29B1, 0xEFEF5D,
            0x984E20, 0x5B3800, 0xD1676D, 0x4A4A4A, 0x7B7B7B, 0x9FEF93, 0x6D6AEF, 0xB2B2B2]),
        // colodore.vpl and pepto-pal.vpl of VICE
        Palette(id: "colodore", name: "Colodore", colors: [
            0x000000, 0xFFFFFF, 0x96282E, 0x5BD6CE, 0x9F2DAD, 0x41B936, 0x2724C4, 0xEFF347,
            0x9F4815, 0x5E3500, 0xDA5F66, 0x474747, 0x787878, 0x91FF84, 0x6864FF, 0xAEAEAE]),
        Palette(id: "pepto", name: "Pepto", colors: [
            0x000000, 0xFFFFFF, 0x68372B, 0x70A4B2, 0x6F3D86, 0x588D43, 0x352879, 0xB8C76F,
            0x6F4F25, 0x433900, 0x9A6759, 0x444444, 0x6C6C6C, 0x9AD284, 0x6C5EB5, 0x959595]),
    ]

    public static func named(_ id: String) -> Palette { all.first { $0.id == id } ?? all[0] }

    /// R, G, B, A bytes in memory, for a texture.
    public var rgba: [UInt32] {
        colors.map { ($0 >> 16 & 0xFF) | ($0 & 0xFF00) | ($0 & 0xFF) << 16 | 0xFF00_0000 }
    }
}

/// Which part of the picture is shown, and where a finger on it is. In pixels of the picture.
public struct PictureGeometry: Equatable {
    public let isPAL: Bool
    public let showsBorders: Bool

    public init(isPAL: Bool, showsBorders: Bool) {
        self.isPAL = isPAL
        self.showsBorders = showsBorders
    }

    /// The first line of the 320x200 screen: raster line 51 of a picture that starts at line 31 (NTSC) or 16 (PAL).
    public var screenTop: Int { isPAL ? 35 : 20 }
    public static let screenLeft = 32

    /// Without borders, eight pixels of them stay, so the screen's edge can still be seen and touched.
    public var visible: (x: Int, y: Int, width: Int, height: Int) {
        showsBorders ? (0, 0, Picture.width, isPAL ? Picture.palHeight : Picture.ntscHeight)
            : (Self.screenLeft - 8, screenTop - 8, 336, 216)
    }

    /// Width divided by height, with the C64's pixels as wide as a TV shows them.
    public var aspect: Double {
        Double(visible.width) * (isPAL ? 0.9365 : 0.75) / Double(visible.height)
    }

    /// A point of the shown picture, 0 to 1 each way, as a place in the whole picture. Stops at its edges.
    public func pixel(atX x: Double, y: Double) -> (x: Double, y: Double) {
        let v = visible
        return (Double(v.x) + min(max(x, 0), 1) * Double(v.width), Double(v.y) + min(max(y, 0), 1) * Double(v.height))
    }

    /// The same place as MouseInput's absolute report wants it: 0 to 65535 over what the TeensyROM+ takes for the
    /// visible frame, which isn't quite our picture. From LightPenMath.h: a light pen position of -6 to 206 (NTSC) or
    /// 198 (PAL) across, where the screen starts at 12 and a step is two pixels, and raster lines 22 to 262 (NTSC) or
    /// 16 to 299 (PAL), where the screen starts at 51.
    public func teensyROM(x: Double, y: Double) -> (x: UInt16, y: UInt16) {
        let pen = 12 + (x - Double(Self.screenLeft)) / 2, line = 51 + y - Double(screenTop)
        let right = isPAL ? 198.0 : 206, top = isPAL ? 16.0 : 22, bottom = isPAL ? 299.0 : 262
        func share(_ v: Double, _ from: Double, _ to: Double) -> UInt16 {
            UInt16((min(max((v - from) / (to - from), 0), 1) * 65535).rounded())
        }
        return (share(pen, -6, right), share(line, top, bottom))
    }

    /// The same place on the 320x200 screen, for a pointer that lives there.
    public func screen(x: Double, y: Double) -> (x: Int, y: Int) {
        (min(max(Int(x) - Self.screenLeft, 0), 319), min(max(Int(y) - screenTop, 0), 199))
    }
}
