import C64Link
import MetalKit
import SwiftUI

/// The C64's picture, drawn with Metal, and the fingers and keys on it.
struct PictureView: UIViewRepresentable {
    let model: PlayModel
    let geometry: PictureGeometry
    let palette: Palette
    let scanlines: Bool

    func makeCoordinator() -> PictureRenderer? { PictureRenderer(pictures: model.pictures) }

    func makeUIView(context: Context) -> PictureTouchView {
        let view = PictureTouchView(frame: .zero, device: context.coordinator?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.isMultipleTouchEnabled = true
        view.delegate = context.coordinator
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "picture"
        view.accessibilityLabel = "C64 screen"
        view.accessibilityTraits = .allowsDirectInteraction
        return view
    }

    func updateUIView(_ view: PictureTouchView, context: Context) {
        context.coordinator?.look(geometry: geometry, palette: palette, scanlines: scanlines)
        view.geometry = geometry
        view.model = model
        if view.mode != model.mode {
            view.letGo()
            view.mode = model.mode
        }
    }

    static func dismantleUIView(_ view: PictureTouchView, coordinator: PictureRenderer?) {
        view.isPaused = true
        view.letGo()
    }
}

@MainActor
final class PictureRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let pictures: PictureStore

    private var picture: Picture?
    private var geometry = PictureGeometry(isPAL: false, showsBorders: true)
    private var palette = Palette.all[0]
    private var scanlines = false
    private var texture: MTLTexture?
    private var changed = true

    init?(pictures: PictureStore) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else { return nil }
        let description = MTLRenderPipelineDescriptor()
        description.vertexFunction = library.makeFunction(name: "pictureVertex")
        description.fragmentFunction = library.makeFunction(name: "pictureFragment")
        description.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: description) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.pictures = pictures
    }

    func look(geometry: PictureGeometry, palette: Palette, scanlines: Bool) {
        self.geometry = geometry
        self.palette = palette
        self.scanlines = scanlines
        changed = true
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { changed = true }

    func draw(in view: MTKView) {
        if let new = pictures.take() {
            picture = new
            changed = true
        }
        guard changed, let picture else { return }
        let part = PictureGeometry(isPAL: picture.isPAL, showsBorders: geometry.showsBorders).visible
        guard let texture = upload(picture, part.x, part.y, part.width, part.height),
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        changed = false
        struct Look { // as in Shaders.metal
            var size: SIMD2<Float>
            var scanlines: Float
        }
        var look = Look(size: [Float(part.width), Float(part.height)], scanlines: scanlines ? 0.6 : 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&look, length: MemoryLayout<Look>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    /// A new texture for each picture: the display may still read the one before.
    private func upload(_ picture: Picture, _ x: Int, _ y: Int, _ width: Int, _ height: Int) -> MTLTexture? {
        let colors = palette.rgba
        var out = [UInt32](repeating: 0, count: width * height)
        picture.pixels.withUnsafeBufferPointer { from in
            for line in 0 ..< height {
                let start = (y + line) * Picture.width + x
                for column in 0 ..< width { out[line * width + column] = colors[Int(from[start + column])] }
            }
        }
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        description.storageMode = .shared
        let texture = device.makeTexture(descriptor: description)
        texture?.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: out, bytesPerRow: width * 4)
        return texture
    }
}

/// Fingers and a connected keyboard.
final class PictureTouchView: MTKView {
    var geometry = PictureGeometry(isPAL: false, showsBorders: true)
    var mode = ControlMode.touch
    weak var model: PlayModel?

    private var finger: UITouch?
    private var others: Set<UITouch> = []
    private var place = (x: 0.0, y: 0.0)
    private var trackpad = Trackpad()
    private var keys: [UIKeyboardHIDUsage: C64Key] = [:]

    override var canBecomeFirstResponder: Bool { true }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder() }
    }

    func letGo() {
        if mode == .touch, finger != nil { model?.input?.touch(down: false, x: place.x, y: place.y) }
        if mode == .trackpad { send(trackpad.cancel()) }
        finger = nil
        others = []
        keys.values.forEach { model?.input?.key($0, down: false) }
        keys = [:]
    }

    // MARK: - Fingers

    private func share(_ touch: UITouch) -> (x: Double, y: Double) {
        let at = touch.preciseLocation(in: self)
        return (at.x / max(bounds.width, 1), at.y / max(bounds.height, 1))
    }

    /// Movement in C64 pixels, which may go on beyond the picture's edge.
    private func pad(_ touch: UITouch) -> (x: Double, y: Double) {
        let s = share(touch)
        return (s.x * Double(geometry.visible.width), s.y * Double(geometry.visible.height))
    }

    private func send(_ output: [Trackpad.Output]) {
        for action in output {
            switch action {
            case let .move(dx, dy): model?.input?.move(dx: dx, dy: dy)
            case let .button(button, down): model?.input?.button(button, down: down)
            }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        becomeFirstResponder()
        for touch in touches {
            if finger == nil && others.isEmpty { finger = touch } else { others.insert(touch) }
            if mode == .trackpad {
                let at = pad(touch)
                send(trackpad.down(time: touch.timestamp, x: at.x, y: at.y))
            }
        }
        if mode == .touch, let finger, touches.contains(finger) { point(finger) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        if mode == .touch { point(finger) }
        if mode == .trackpad {
            let at = pad(finger)
            send(trackpad.move(x: at.x, y: at.y))
        }
    }

    private func point(_ touch: UITouch) {
        let at = share(touch)
        place = geometry.pixel(atX: at.x, y: at.y)
        model?.input?.touch(down: true, x: place.x, y: place.y)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, cancelled: true) }

    private func lift(_ touches: Set<UITouch>, cancelled: Bool) {
        others.subtract(touches)
        if let finger, touches.contains(finger) {
            if mode == .touch { model?.input?.touch(down: false, x: place.x, y: place.y) }
            self.finger = nil
        }
        guard mode == .trackpad else { return }
        if cancelled { send(trackpad.cancel()) } else if finger == nil && others.isEmpty, let last = touches.first {
            send(trackpad.up(time: last.timestamp))
        }
    }

    // MARK: - Keyboard

    private static let named: [UIKeyboardHIDUsage: (C64Key, shift: Bool)] = [
        .keyboardReturnOrEnter: (.returnKey, false), .keypadEnter: (.returnKey, false), .keyboardDeleteOrBackspace: (.instDel, false),
        .keyboardEscape: (.runStop, false), .keyboardPageUp: (.restore, false), .keyboardHome: (.clrHome, false),
        .keyboardDownArrow: (.cursorUpDown, false), .keyboardUpArrow: (.cursorUpDown, true),
        .keyboardRightArrow: (.cursorLeftRight, false), .keyboardLeftArrow: (.cursorLeftRight, true),
        .keyboardF1: (.f1, false), .keyboardF2: (.f1, true), .keyboardF3: (.f3, false), .keyboardF4: (.f3, true),
        .keyboardF5: (.f5, false), .keyboardF6: (.f5, true), .keyboardF7: (.f7, false), .keyboardF8: (.f7, true),
    ]

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = presses
        for press in presses {
            guard let key = press.key, !key.modifierFlags.contains(.command) else { continue }
            var found = Self.named[key.keyCode].map { (key: $0.0, shift: $0.shift || key.modifierFlags.contains(.shift)) }
            var modifiers: Set<C64Key> = []
            if key.modifierFlags.contains(.control) { modifiers.insert(.ctrl) }
            if key.modifierFlags.contains(.alternate) { modifiers.insert(.commodore) }
            if found == nil {
                // With CTRL or C= held, the character would be another one
                let text = modifiers.isEmpty ? key.characters : key.charactersIgnoringModifiers
                found = text.first.flatMap { C64Key.forCharacter($0) }
            }
            guard let found else { continue }
            if found.shift { modifiers.insert(.leftShift) }
            keys[key.keyCode] = found.key
            model?.input?.key(found.key, modifiers: modifiers, down: true)
            rest.remove(press)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    private func release(_ presses: Set<UIPress>) -> Set<UIPress> {
        presses.filter { press in
            guard let code = press.key?.keyCode, let key = keys.removeValue(forKey: code) else { return true }
            model?.input?.key(key, down: false)
            return false
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = release(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = release(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}
