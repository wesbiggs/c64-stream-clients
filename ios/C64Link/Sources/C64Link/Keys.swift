import Foundation

/// A key of the C64's keyboard. The raw values are the names that the Ultimate's `machine:input` uses.
public enum C64Key: String, CaseIterable, Sendable {
    case a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z
    case n0 = "0", n1 = "1", n2 = "2", n3 = "3", n4 = "4", n5 = "5", n6 = "6", n7 = "7", n8 = "8", n9 = "9"
    case plus, minus, pound, at, star, colon, semicolon, equals, comma, period, slash, space
    case arrowUp = "arrow_up", arrowLeft = "arrow_left"
    case returnKey = "return", instDel = "inst_del", clrHome = "clr_home", runStop = "run_stop", restore
    case cursorUpDown = "cursor_up_down", cursorLeftRight = "cursor_left_right"
    case f1, f3, f5, f7
    case leftShift = "left_shift", rightShift = "right_shift", commodore, ctrl

    public var isModifier: Bool { [.leftShift, .rightShift, .commodore, .ctrl].contains(self) }

    /// The key and whether SHIFT goes with it, for a character typed on another keyboard.
    public static func forCharacter(_ character: Character) -> (key: C64Key, shift: Bool)? {
        if let ascii = character.asciiValue, character.isLetter || character.isNumber,
           let key = C64Key(rawValue: character.lowercased()) {
            return (key, (65 ... 90).contains(ascii))
        }
        if let key = plain[character] { return (key, false) }
        if let key = shifted[character] { return (key, true) }
        return nil
    }

    private static let plain: [Character: C64Key] = [
        " ": .space, "+": .plus, "-": .minus, "£": .pound, "@": .at, "*": .star, ":": .colon, ";": .semicolon,
        "=": .equals, ",": .comma, ".": .period, "/": .slash, "^": .arrowUp, "_": .arrowLeft, "\r": .returnKey, "\n": .returnKey,
    ]
    private static let shifted: [Character: C64Key] = [
        "!": .n1, "\"": .n2, "#": .n3, "$": .n4, "%": .n5, "&": .n6, "'": .n7, "(": .n8, ")": .n9,
        "[": .colon, "]": .semicolon, "<": .comma, ">": .period, "?": .slash,
    ]

    /// What the KERNAL puts into its keyboard buffer for this key, or nil when it puts nothing there that would help:
    /// RUN/STOP and RESTORE work in other ways, and a modifier alone types nothing.
    public func petscii(with modifiers: Set<C64Key>) -> UInt8? {
        let shift = modifiers.contains(.leftShift) || modifiers.contains(.rightShift)
        if modifiers.contains(.ctrl) {
            if rawValue.count == 1, let ascii = rawValue.first?.asciiValue {
                if ascii >= 97 { return ascii - 96 }
                // The colors and reverse on and off, on 1 to 0
                let colors: [UInt8] = [0x92, 0x90, 0x05, 0x1C, 0x9F, 0x9C, 0x1E, 0x1F, 0x9E, 0x12]
                return colors[Int(ascii - 48)]
            }
            return nil
        }
        if modifiers.contains(.commodore) {
            let colors: [UInt8] = [0x81, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B] // C= and 1 to 8
            if let digit = Int(rawValue), (1 ... 8).contains(digit) { return colors[digit - 1] }
            // C= and A to Z: the graphics on the left of each key
            let graphics: [UInt8] = [0xB0, 0xBF, 0xBC, 0xAC, 0xB1, 0xBB, 0xA5, 0xB4, 0xA2, 0xB5, 0xA1, 0xB6, 0xA7,
                                     0xAA, 0xB9, 0xAF, 0xAB, 0xB2, 0xAE, 0xA3, 0xB8, 0xBE, 0xB3, 0xBD, 0xB7, 0xAD]
            if rawValue.count == 1, let ascii = rawValue.first?.asciiValue, ascii >= 97 { return graphics[Int(ascii - 97)] }
            return nil
        }
        if rawValue.count == 1, let ascii = rawValue.first?.asciiValue {
            if ascii >= 97 { return ascii - 97 + (shift ? 0xC1 : 0x41) }
            return shift ? (ascii == 48 ? nil : ascii - 16) : ascii
        }
        switch self {
        case .space: return shift ? 0xA0 : 0x20
        case .plus: return shift ? 0xDB : 0x2B
        case .minus: return shift ? 0xDD : 0x2D
        case .pound: return shift ? 0xA9 : 0x5C
        case .at: return shift ? 0xBA : 0x40
        case .star: return shift ? 0xC0 : 0x2A
        case .colon: return shift ? 0x5B : 0x3A
        case .semicolon: return shift ? 0x5D : 0x3B
        case .equals: return 0x3D
        case .comma: return shift ? 0x3C : 0x2C
        case .period: return shift ? 0x3E : 0x2E
        case .slash: return shift ? 0x3F : 0x2F
        case .arrowUp: return shift ? 0xDE : 0x5E
        case .arrowLeft: return 0x5F
        case .returnKey: return shift ? 0x8D : 0x0D
        case .instDel: return shift ? 0x94 : 0x14
        case .clrHome: return shift ? 0x93 : 0x13
        case .cursorUpDown: return shift ? 0x91 : 0x11
        case .cursorLeftRight: return shift ? 0x9D : 0x1D
        case .f1: return shift ? 0x89 : 0x85
        case .f3: return shift ? 0x8A : 0x86
        case .f5: return shift ? 0x8B : 0x87
        case .f7: return shift ? 0x8C : 0x88
        default: return nil
        }
    }
}
