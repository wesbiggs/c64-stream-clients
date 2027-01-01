import C64Link
import SwiftUI

/// The first screen: the devices that were added, and those found nearby.
struct DevicesView: View {
    let store: DeviceStore
    let open: (Device) -> Void

    @State private var editing: Device?
    @State private var found: [Device] = []
    @State private var searching = false
    @State private var searched = false

    var body: some View {
        NavigationStack {
            List {
                if !store.devices.isEmpty {
                    Section("My devices") {
                        ForEach(store.devices) { device in
                            Button { open(device) } label: { DeviceRow(device: device) }
                                .swipeActions {
                                    Button("Delete", role: .destructive) { store.remove(device) }
                                    Button("Edit") { editing = device }
                                }
                                .contextMenu {
                                    Button("Edit", systemImage: "pencil") { editing = device }
                                    Button("Delete", systemImage: "trash", role: .destructive) { store.remove(device) }
                                }
                        }
                    }
                }
                Section {
                    ForEach(found) { device in
                        Button {
                            store.save(device)
                            found.removeAll { $0.id == device.id }
                            open(device)
                        } label: { DeviceRow(device: device) }
                    }
                    Button { search() } label: {
                        HStack {
                            Label("Find devices", systemImage: "magnifyingglass")
                            if searching {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(searching)
                    Button("Add by address", systemImage: "plus") { editing = Device(name: "", address: "", kind: .teensyROM) }
                } header: {
                    Text("On this network")
                } footer: {
                    if searched && found.isEmpty && !searching {
                        Text("Nothing new was found. Check that this device and the C64 are on the same network, and that C64 Touch may use the local network (Settings > Privacy & Security > Local Network).")
                    }
                }
            }
            .navigationTitle("C64 Touch")
            .sheet(item: $editing) { DeviceEditor(device: $0) { store.save($0) } }
        }
    }

    private func search() {
        searching = true
        searched = true
        found = []
        Task.detached {
            Discovery.scan { device in
                Task { @MainActor in
                    if !store.devices.contains(where: { $0.address == device.address }) { found.append(device) }
                }
            }
            await MainActor.run { searching = false }
        }
    }
}

private struct DeviceRow: View {
    let device: Device
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: device.kind == .teensyROM ? "cpu" : "desktopcomputer")
                .font(.title2)
                .frame(width: 34)
            VStack(alignment: .leading) {
                Text(device.name).font(.headline)
                Text("\(device.kind.title), \(device.address)").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .padding(.vertical, 4)
    }
}

extension Device.Kind {
    var title: String {
        switch self {
        case .teensyROM: "TeensyROM+"
        case .ultimate: "Ultimate"
        }
    }
}

private struct DeviceEditor: View {
    @State var device: Device
    let save: (Device) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var checking = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address, such as c64.local", text: $device.address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Name", text: $device.name)
                }
                Section {
                    Picker("Kind", selection: $device.kind) {
                        ForEach(Device.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if device.kind == .ultimate { SecureField("Network password, if it has one", text: $device.password) }
                    Button { check() } label: {
                        HStack {
                            Text("Check the connection")
                            if checking {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(address.isEmpty || checking)
                } footer: {
                    if let problem { Text(problem) }
                }
            }
            .navigationTitle("Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        device.address = address
                        if device.name.isEmpty { device.name = address }
                        save(device)
                        dismiss()
                    }
                    .disabled(address.isEmpty)
                }
            }
        }
    }

    private var address: String { device.address.trimmingCharacters(in: .whitespaces) }

    private func check() {
        checking = true
        let address = address, password = device.password
        Task.detached {
            let result = Result { try Discovery.kind(of: address, password: password) }
            await MainActor.run {
                checking = false
                switch result {
                case let .success(found):
                    device.kind = found.kind
                    if device.name.isEmpty { device.name = found.name }
                    problem = "Found: \(found.name)"
                case let .failure(error):
                    problem = error.localizedDescription
                }
            }
        }
    }
}
