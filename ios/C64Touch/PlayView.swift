import C64Link
import SwiftUI

/// The C64's screen and its controls.
struct PlayView: View {
    let close: () -> Void
    @State private var model: PlayModel
    @State private var showsKeyboard = false
    @State private var asking: Question?
    @State private var directions: Set<JoystickInput> = []
    @State private var fire = false
    @AppStorage("borders") private var showsBorders = true
    @AppStorage("palette") private var palette = Palette.all[0].id
    @AppStorage("scanlines") private var scanlines = false
    @AppStorage("muted") private var muted = false
    @AppStorage("port") private var port = 2
    @Environment(\.scenePhase) private var phase

    private enum Question { case menu, reset }

    init(device: Device, close: @escaping () -> Void) {
        self.close = close
        _model = State(initialValue: PlayModel(device: device))
    }

    private var geometry: PictureGeometry { PictureGeometry(isPAL: model.isPAL, showsBorders: showsBorders) }
    private var showsStick: Bool { model.mode == .joystick && !showsKeyboard }

    var body: some View {
        GeometryReader { area in
            if area.size.width > area.size.height { wide(area.size) } else { tall(area.size) }
        }
        .background(Color.black)
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all) // the TeensyROM has a swipe of its own from the bottom edge
        .statusBarHidden()
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            model.start(muted: muted)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.stop()
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: model.start(muted: muted)
            case .background: model.stop()
            default: model.input?.releaseAll()
            }
        }
        .onChange(of: muted) { _, muted in model.setMuted(muted) }
        .confirmationDialog(asking == .reset ? "Reset the C64?" : "Go back to the TeensyROM's menu?", isPresented: .init(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                            titleVisibility: .visible, presenting: asking) { question in
            Button(question == .reset ? "Reset" : "Go to the menu", role: .destructive) {
                if question == .reset { model.input?.reset() } else { model.input?.menu() }
            }
        } message: { _ in Text("The running program ends, and what it hasn't saved is lost.") }
    }

    // MARK: - Layout

    private static let bar = 52.0

    private func wide(_ size: CGSize) -> some View {
        let keyboard = showsKeyboard ? min(size.height * 0.45, size.width * 0.32) : 0
        // The buttons take the whole height: a phone's isn't enough for them above the keyboard
        return HStack(spacing: 0) {
            VStack(spacing: 4) { buttons }.frame(width: Self.bar)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if showsStick { stick.padding(8).frame(maxWidth: 240) }
                    picture.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showsStick { fireButton.padding(16).frame(maxWidth: 170) }
                }
                if showsKeyboard { KeyboardView(model: model).frame(height: keyboard) }
            }
        }
    }

    private func tall(_ size: CGSize) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) { buttons }.frame(height: Self.bar)
            picture.frame(maxHeight: size.width / geometry.aspect)
            if showsKeyboard {
                KeyboardView(model: model).frame(height: min(size.width * 0.62, 420))
            } else if showsStick {
                HStack {
                    stick.frame(maxWidth: 260)
                    Spacer(minLength: 24)
                    fireButton.frame(maxWidth: 150)
                }
                .padding(20)
                .frame(maxHeight: 300)
            }
            Spacer(minLength: 0)
        }
    }

    private var picture: some View {
        PictureView(model: model, geometry: geometry, palette: .named(palette), scanlines: scanlines)
            .aspectRatio(geometry.aspect, contentMode: .fit)
            .overlay { if model.state != .playing { status } }
            .overlay(alignment: .top) {
                if let problem = model.problem {
                    Text(problem)
                        .font(.callout)
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .padding()
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("problem")
                }
            }
    }

    private var status: some View {
        VStack(spacing: 14) {
            switch model.state {
            case .connecting, .playing:
                ProgressView()
                Text("Connecting to \(model.device.name)")
            case .waiting:
                Text("No picture yet").font(.headline)
                Text(model.device.kind == .teensyROM
                    ? "The stream server answers, but nothing arrives. Is the C64 on?"
                    : "The Ultimate answers, but nothing arrives. It streams through its Ethernet port only, not over its own WiFi.")
            case .taken:
                Text("Another program takes the picture").font(.headline)
                Text("An Ultimate sends to one receiver at a time.")
                again
            case let .failed(why):
                Text("Can't connect").font(.headline)
                Text(why)
                again
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }

    private var again: some View {
        Button("Try again") {
            model.stop()
            model.start(muted: muted)
        }
        .buttonStyle(.borderedProminent)
    }

    // MARK: - Controls

    private var stick: some View {
        StickView {
            directions = $0
            sendJoystick()
        }
    }

    private var fireButton: some View {
        FireButton {
            fire = $0
            sendJoystick()
        }
    }

    private func sendJoystick() { model.input?.joystick(port: port, held: directions.union(fire ? [.fire] : [])) }

    @ViewBuilder private var buttons: some View {
        Button { close() } label: { symbol("chevron.left") }
            .accessibilityLabel("Devices")
        Menu {
            Picker("Fingers", selection: $model.mode) {
                ForEach(model.modes, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            if model.abilities.joystick {
                Picker("Joystick port", selection: $port) {
                    Text("Port 1").tag(1)
                    Text("Port 2").tag(2)
                }
            }
        } label: { symbol(model.mode.symbol) }
            .accessibilityLabel("What fingers do")
            .accessibilityIdentifier("mode")
        Button { showsKeyboard.toggle() } label: { symbol(showsKeyboard ? "keyboard.fill" : "keyboard") }
            .accessibilityLabel("Keyboard")
            .accessibilityIdentifier("keyboard")
        Menu {
            Toggle("Borders", isOn: $showsBorders)
            Toggle("Scan lines", isOn: $scanlines)
            Picker("Colors", selection: $palette) { ForEach(Palette.all) { Text($0.name).tag($0.id) } }
        } label: { symbol("display") }
            .accessibilityLabel("Picture")
        Button { muted.toggle() } label: { symbol(muted ? "speaker.slash" : "speaker.wave.2") }
            .accessibilityLabel(muted ? "Sound on" : "Sound off")
        Menu {
            if model.device.kind == .ultimate {
                Button("Ultimate menu", systemImage: "list.bullet") { model.input?.menu() }
            } else {
                Button("TeensyROM menu", systemImage: "list.bullet") { asking = .menu }
            }
            Button("Reset", systemImage: "arrow.counterclockwise", role: .destructive) { asking = .reset }
        } label: { symbol("power") }
            .accessibilityLabel("C64")
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 20))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}
