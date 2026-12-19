import Foundation
import Security

/// What is known about a secret that is read in the background.
enum KeyStatus: Equatable {
    /// The keychain has not answered yet — macOS may be asking the user. The key is neither there nor missing.
    case reading
    /// The keychain has answered: with the key, or with "there is none".
    case known
    /// The item is there, but the keychain did not hand it over (the user said no, …).
    case refused
}

/// A secret in the login keychain (a generic password). The Claude API key bills real money, so it does not
/// sit in the preferences file where any program running as the user could read it.
///
/// A call into the keychain can stand still for as long as the user takes to answer a question macOS puts to
/// them, so nothing that runs on the main thread may call the plain forms: use the ones that work in the background.
///
/// Why macOS asks at all, though ATFM is signed with the same certificate every time: beside the list of
/// trusted apps (matched by signature — a rebuilt ATFM passes that) every item of the login keychain has a
/// "partition list", which macOS itself fills in from the program that made the item. For an app signed
/// without an Apple team that entry is the hash of that one binary (`cdhash:…`), so each new build is a stranger
/// once, until the user answers "항상 허용". How the item is made does not change this: the list is added whatever
/// access is asked for (even "any application"), and it takes the keychain password to change it.
enum KeyVault {
    static let claudeService = "ATFM Claude API key"
    static let account = "ATFM"

    /// What the keychain said when asked for a secret.
    enum Lookup: Equatable {
        case found(String)
        /// There is no such item.
        case missing
        /// The item is there but was not handed over.
        case refused(OSStatus)
    }

    /// One call at a time, on a thread that may wait as long as it takes.
    private static let queue = DispatchQueue(label: "ATFM.KeyVault", qos: .userInitiated)

    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// Blocks until the keychain answers. Not for the main thread.
    static func lookUp(_ service: String) -> Lookup {
        var query = query(service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess else { return .refused(status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else { return .missing }
        return .found(value)
    }

    /// Blocks until the keychain answers. Not for the main thread.
    static func read(_ service: String) -> String? {
        if case .found(let value) = lookUp(service) { return value }
        return nil
    }

    /// Stores the value (an empty one removes the item). Returns the keychain's status: `errSecSuccess` when it worked.
    /// Blocks until the keychain answers. Not for the main thread.
    @discardableResult
    static func write(_ value: String, to service: String) -> OSStatus {
        let query = query(service)
        guard !value.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecItemNotFound ? errSecSuccess : status
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = service
        return SecItemAdd(item as CFDictionary, nil)
    }

    // MARK: In the background

    static func lookUpInBackground(_ service: String) async -> Lookup {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: lookUp(service)) }
        }
    }

    static func writeInBackground(_ value: String, to service: String) async -> OSStatus {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: write(value, to: service)) }
        }
    }

    /// Debug: a made-up answer after a made-up wait. It holds the same queue up the same way a question to the
    /// user would, and never goes near the keychain.
    static func pretend(_ answer: Lookup, after seconds: TimeInterval) async -> Lookup {
        await withCheckedContinuation { continuation in
            queue.async {
                Thread.sleep(forTimeInterval: seconds)
                continuation.resume(returning: answer)
            }
        }
    }
}
