import C64Link
import SwiftUI

/// The C64's keyboard. SHIFT, C= and CTRL stay down until the next key.
struct KeyboardView: View {
    let model: PlayModel
    @State private var modifiers: Set<C64Key> = []

    private struct Key: Identifiable {
        let key: C64Key
        let label: String
        var width = 1.0
        var shifted = false
        var id: String { key.rawValue + (shifted ? "+" : "") + label }
        init(_ key: C64Key, _ label: String? = nil, width: Double = 1, shifted: Bool = false) {
            self.key = key
            self.label = label ?? key.rawValue.uppercased()
            self.width = width
            self.shifted = shifted
        }
    }

    // Each row is 16 keys wide
    private static let rows: [[Key]] = [
        [Key(.arrowLeft, "←"), Key(.n1), Key(.n2), Key(.n3), Key(.n4), Key(.n5), Key(.n6), Key(.n7), Key(.n8), Key(.n9), Key(.n0),
         Key(.plus, "+"), Key(.minus, "-"), Key(.pound, "£"), Key(.clrHome, "HOME"), Key(.instDel, "DEL")],
        [Key(.ctrl, "CTRL", width: 1.5)] + "qwertyuiop".map { Key(C64Key(rawValue: String($0))!) }
            + [Key(.at, "@"), Key(.star, "*"), Key(.arrowUp, "↑"), Key(.restore, "RESTORE", width: 1.5)],
        [Key(.runStop, "STOP", width: 1.8)] + "asdfghjkl".map { Key(C64Key(rawValue: String($0))!) }
            + [Key(.colon, ":"), Key(.semicolon, ";"), Key(.equals, "="), Key(.returnKey, "RETURN", width: 2.2)],
        [Key(.commodore, "C=", width: 1.2), Key(.leftShift, "SHIFT", width: 1.9)] + "zxcvbnm".map { Key(C64Key(rawValue: String($0))!) }
            + [Key(.comma, ","), Key(.period, "."), Key(.slash, "/"), Key(.rightShift, "SHIFT", width: 1.9), Key(.cursorUpDown, "▲", shifted: true)],
        [Key(.f1), Key(.f3), Key(.f5), Key(.f7), Key(.space, "", width: 9), Key(.cursorLeftRight, "◀", shifted: true),
         Key(.cursorUpDown, "▼"), Key(.cursorLeftRight, "▶")],
    ]

    var body: some View {
        GeometryReader { area in
            let gap = 3.0, unit = area.size.width / 16, height = area.size.height / Double(Self.rows.count)
            VStack(spacing: 0) {
                ForEach(Self.rows.indices, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(Self.rows[row]) { key in
                            KeyCap(label: label(key), isOn: modifiers.contains(key.key), isUsable: isUsable(key)) { down in press(key, down) }
                                .padding(gap / 2)
                                .frame(width: unit * key.width, height: height)
                        }
                    }
                }
            }
        }
        .onDisappear { model.input?.releaseAll() }
    }

    private var shift: Bool { modifiers.contains(.leftShift) || modifiers.contains(.rightShift) }

    private func label(_ key: Key) -> String {
        guard shift else { return key.label }
        switch key.key {
        case .n1: return "!"
        case .n2: return "\""
        case .n3: return "#"
        case .n4: return "$"
        case .n5: return "%"
        case .n6: return "&"
        case .n7: return "'"
        case .n8: return "("
        case .n9: return ")"
        case .colon: return "["
        case .semicolon: return "]"
        case .comma: return "<"
        case .period: return ">"
        case .slash: return "?"
        case .clrHome: return "CLR"
        case .instDel: return "INST"
        case .f1: return "F2"
        case .f3: return "F4"
        case .f5: return "F6"
        case .f7: return "F8"
        default: return key.label
        }
    }

    private func chord(_ key: Key) -> Set<C64Key> { key.shifted ? modifiers.union([.leftShift]) : modifiers }

    private func isUsable(_ key: Key) -> Bool {
        model.abilities.realKeys || key.key.isModifier || key.key.petscii(with: chord(key)) != nil
    }

    private func press(_ key: Key, _ down: Bool) {
        if key.key.isModifier {
            if down { modifiers.formSymmetricDifference([key.key]) }
            return
        }
        model.input?.key(key.key, modifiers: chord(key), down: down)
        if !down { modifiers = [] }
    }
}

private struct KeyCap: View {
    let label: String
    let isOn: Bool
    let isUsable: Bool
    let action: (Bool) -> Void
    @GestureState private var isDown = false // goes back by itself when the system takes the finger

    var body: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(isDown || isOn ? Color.accentColor : Color(white: 0.22))
            .overlay {
                Text(label)
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.35)
                    .padding(.horizontal, 2)
                    .foregroundStyle(.white)
            }
            .opacity(isUsable ? 1 : 0.35)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($isDown) { _, down, _ in down = true })
            .onChange(of: isDown) { _, down in if isUsable { action(down) } }
            .accessibilityElement()
            .accessibilityLabel(label.isEmpty ? "Space" : label)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("key " + (label.isEmpty ? "space" : label))
    }
}
