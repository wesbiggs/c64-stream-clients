import C64Link
import SwiftUI

/// The stick: the place of the finger in the circle gives one of eight directions.
struct StickView: View {
    let change: (Set<JoystickInput>) -> Void
    @GestureState private var finger: CGPoint?

    var body: some View {
        GeometryReader { area in
            let size = min(area.size.width, area.size.height)
            let center = CGPoint(x: area.size.width / 2, y: area.size.height / 2)
            let held = finger.map { Self.directions($0, center, size) } ?? []
            ZStack {
                Circle().fill(Color(white: 0.16))
                ForEach([JoystickInput.up, .right, .down, .left], id: \.self) { direction in
                    let turn = ["up": 0.0, "right": 90, "down": 180, "left": 270][direction.rawValue]!
                    Image(systemName: "arrowtriangle.up.fill")
                        .font(.system(size: size * 0.14))
                        .foregroundStyle(held.contains(direction) ? Color.accentColor : Color(white: 0.45))
                        .offset(y: -size * 0.35)
                        .rotationEffect(.degrees(turn))
                }
            }
            .frame(width: size, height: size)
            .position(center)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($finger) { value, at, _ in at = value.location })
            .onChange(of: held) { _, held in change(held) }
        }
        .accessibilityElement()
        .accessibilityLabel("Joystick")
        .accessibilityIdentifier("stick")
        .accessibilityAddTraits(.allowsDirectInteraction)
    }

    static func directions(_ at: CGPoint, _ center: CGPoint, _ size: Double) -> Set<JoystickInput> {
        let x = at.x - center.x, y = at.y - center.y
        guard hypot(x, y) > size * 0.12 else { return [] }
        // Eight equal slices: a direction counts from 22.5 degrees off the other axis
        var held: Set<JoystickInput> = []
        let slope = tan(Double.pi / 8)
        if abs(x) > abs(y) * slope { held.insert(x < 0 ? .left : .right) }
        if abs(y) > abs(x) * slope { held.insert(y < 0 ? .up : .down) }
        return held
    }
}

struct FireButton: View {
    let change: (Bool) -> Void
    @GestureState private var isDown = false

    var body: some View {
        Circle()
            .fill(isDown ? Color.accentColor : Color(red: 0.65, green: 0.13, blue: 0.13))
            .overlay { Text("FIRE").font(.headline).foregroundStyle(.white) }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).updating($isDown) { _, down, _ in down = true })
            .onChange(of: isDown) { _, down in change(down) }
            .accessibilityElement()
            .accessibilityLabel("Fire")
            .accessibilityIdentifier("fire")
            .accessibilityAddTraits(.isButton)
    }
}
