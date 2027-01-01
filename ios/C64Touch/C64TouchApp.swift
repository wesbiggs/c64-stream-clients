import C64Link
import SwiftUI

@main
struct C64TouchApp: App {
    @State private var store = DeviceStore()
    @State private var playing: Device?

    var body: some Scene {
        WindowGroup {
            Group {
                if let device = playing {
                    PlayView(device: device) { playing = nil }
                        .id(device)
                } else {
                    DevicesView(store: store) { playing = $0 }
                }
            }
            .preferredColorScheme(.dark)
            .onAppear {
                // For tests: -connect 127.0.0.1:8064 opens an Ultimate at once
                if let address = UserDefaults.standard.string(forKey: "connect") {
                    playing = Device(name: address, address: address, kind: .ultimate)
                }
            }
        }
    }
}
