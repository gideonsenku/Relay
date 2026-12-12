//
//  KeychainStore.swift
//  Relay
//
//  Minimal generic-password storage for secrets such as the assistant's API keys.
//
//  An item is either this device's own (never synced, never restored elsewhere) or an
//  iCloud Keychain item, which iCloud syncs end-to-end encrypted to the user's other
//  devices. `synchronizes` picks which one reads and writes use; `migrate` moves the
//  values over when it changes, so only one of the two holds a given account.
//

import Foundation
import Security

enum KeychainStore {
    private static let service = "com.relay.assistant"
    private static let synchronizesKey = "keychain.synchronizes"

    /// Whether secrets live in iCloud Keychain rather than only on this device.
    static var synchronizes: Bool {
        UserDefaults.standard.bool(forKey: synchronizesKey)
    }

    static func string(for account: String) -> String? {
        guard synchronizes else { return read(account, synchronizable: false) }
        // A key iCloud Keychain could not take stays on this device.
        return read(account, synchronizable: true) ?? read(account, synchronizable: false)
    }

    static func deviceString(for account: String) -> String? {
        read(account, synchronizable: false)
    }

    @discardableResult
    static func setDeviceString(_ value: String?, for account: String) -> Bool {
        write(value, for: account, synchronizable: false)
    }

    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        guard synchronizes else { return write(value, for: account, synchronizable: false) }
        guard value?.isEmpty == false else {
            let synced = write(nil, for: account, synchronizable: true)
            return write(nil, for: account, synchronizable: false) && synced
        }
        if write(value, for: account, synchronizable: true) {
            write(nil, for: account, synchronizable: false)
            return true
        }
        return write(value, for: account, synchronizable: false)
    }

    /// Switches between iCloud Keychain and this device's keychain, carrying `accounts`
    /// over. Turning sync on adopts a key another device already synced (iCloud wins),
    /// else uploads this device's. Turning it off keeps a copy here and leaves the
    /// iCloud item alone, since deleting it would remove the key from every device.
    static func migrate(synchronizes on: Bool, accounts: [String]) {
        guard on != synchronizes else { return }
        for account in accounts {
            let local = read(account, synchronizable: false)
            let synced = read(account, synchronizable: true)
            if on {
                // Only drop this device's copy once iCloud Keychain holds the key.
                if synced != nil || (local.map { write($0, for: account, synchronizable: true) } ?? false) {
                    write(nil, for: account, synchronizable: false)
                }
            } else if local == nil, let synced {
                write(synced, for: account, synchronizable: false)
            }
        }
        UserDefaults.standard.set(on, forKey: synchronizesKey)
    }

    private static func read(_ account: String, synchronizable: Bool) -> String? {
        var query = baseQuery(account, synchronizable: synchronizable)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private static func write(_ value: String?, for account: String, synchronizable: Bool) -> Bool {
        let query = baseQuery(account, synchronizable: synchronizable)
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query
        add[kSecValueData as String] = data
        // Readable in the background. A device-only item is never synced or restored to
        // another device; an iCloud Keychain item cannot be device-only.
        add[kSecAttrAccessible as String] = synchronizable
            ? kSecAttrAccessibleAfterFirstUnlock
            : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private static func baseQuery(_ account: String, synchronizable: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: synchronizable ? kCFBooleanTrue! : kCFBooleanFalse!,
        ]
    }
}
