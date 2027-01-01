import C64Link
import Foundation
import Observation
import Security

/// The devices the user has added. Passwords go to the keychain, the rest to the app's settings.
@MainActor @Observable
final class DeviceStore {
    private(set) var devices: [Device] = []
    private static let key = "devices"

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode([Device].self, from: data) else { return }
        devices = saved.map { device in
            var device = device
            device.password = Keychain.password(for: device.id) ?? ""
            return device
        }
    }

    /// Adds a device, or replaces the one with the same id.
    func save(_ device: Device) {
        if let at = devices.firstIndex(where: { $0.id == device.id }) { devices[at] = device } else { devices.append(device) }
        Keychain.set(device.password, for: device.id)
        write()
    }

    func remove(_ device: Device) {
        devices.removeAll { $0.id == device.id }
        Keychain.set("", for: device.id)
        write()
    }

    private func write() {
        let open = devices.map { device in
            var device = device
            device.password = ""
            return device
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(open), forKey: Self.key)
    }
}

private enum Keychain {
    private static func query(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "C64 Touch", kSecAttrAccount: id.uuidString]
    }

    static func password(for id: UUID) -> String? {
        var query = query(id)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ password: String, for id: UUID) {
        SecItemDelete(query(id) as CFDictionary)
        guard !password.isEmpty else { return }
        var item = query(id)
        item[kSecValueData] = Data(password.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}
