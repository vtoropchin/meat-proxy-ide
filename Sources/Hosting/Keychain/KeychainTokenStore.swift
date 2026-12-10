import Core
import Foundation
import Security

/// Personal access token в Keychain пользователя: generic password, сервис по виду хостинга,
/// аккаунт — хост. Записывается только по действию пользователя (ввод PAT).
public struct KeychainTokenStore: HostingTokenStoring {
    public enum Failure: Error, Equatable {
        case keychain(OSStatus)
        case emptyToken
    }

    private let servicePrefix: String

    public init(servicePrefix: String = "MeatProxyIDE") {
        self.servicePrefix = servicePrefix
    }

    func service(for kind: HostingKind) -> String { "\(servicePrefix) \(kind.displayName) token" }

    public func token(for host: String, kind: HostingKind) async -> HostingToken? {
        var query = baseQuery(host: host, kind: kind)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
            let value = String(data: data, encoding: .utf8), !value.isEmpty
        else { return nil }
        return HostingToken(value: value, source: .keychain)
    }

    public func saveToken(_ value: String, for host: String, kind: HostingKind) async throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw Failure.emptyToken }
        let data = Data(value.utf8)
        let query = baseQuery(host: host, kind: kind)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            item[kSecAttrLabel as String] = "\(service(for: kind)) (\(host))"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    public func deleteToken(for host: String, kind: HostingKind) async throws {
        let status = SecItemDelete(baseQuery(host: host, kind: kind) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }

    private func baseQuery(host: String, kind: HostingKind) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: kind),
            kSecAttrAccount as String: host.lowercased(),
        ]
    }
}
