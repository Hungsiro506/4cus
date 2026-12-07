import Foundation
import Security

/** Where API keys and OAuth refresh tokens are kept. */
protocol SecretStore: AnyObject {
    func get(_ name: String) -> String?
    func set(_ value: String, for name: String) throws
    func remove(_ name: String)
}

/** Failure talking to the Keychain. */
struct KeychainError: Error, LocalizedError {
    var status: OSStatus

    var errorDescription: String? {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
        return "Keychain error: \(message)"
    }
}

/** Stores secrets as generic passwords in the login Keychain. */
final class KeychainSecretStore: SecretStore {
    private let service: String

    init(service: String = "dev.fourcus.app") {
        self.service = service
    }

    private func baseQuery(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name
        ]
    }

    func get(_ name: String) -> String? {
        var query = baseQuery(name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func set(_ value: String, for name: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(baseQuery(name) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        if status != errSecItemNotFound { throw KeychainError(status: status) }
        var attributes = baseQuery(name)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus != errSecSuccess { throw KeychainError(status: addStatus) }
    }

    func remove(_ name: String) {
        SecItemDelete(baseQuery(name) as CFDictionary)
    }
}

/** A secret store that lives in memory, used by tests. */
final class InMemorySecretStore: SecretStore {
    private var values: [String: String] = [:]

    func get(_ name: String) -> String? { values[name] }

    func set(_ value: String, for name: String) throws { values[name] = value }

    func remove(_ name: String) { values[name] = nil }
}

extension WatchModelProvider {
    /** The Keychain entry that holds this vendor's API key. */
    var secretName: String {
        switch self {
        case .gemini: return SecretName.gemini
        case .anthropic: return SecretName.anthropic
        case .openai: return SecretName.openai
        }
    }
}

enum SecretName {
    static let gemini = "api.gemini"
    static let anthropic = "api.anthropic"
    static let openai = "api.openai"
    static let helperToken = "helper.token"
    static let whatsappAuth = "whatsapp.auth"

    static func slackToken(workspace: String) -> String { "slack.user.\(workspace)" }
    static func refreshToken(accountID: UUID) -> String { "oauth.refresh.\(accountID.uuidString)" }
    static let slackWorkspaces = "slack.workspaces"
    static let googleClientSecret = "oauth.google.clientSecret"
}

/** Keeps the list of Slack workspace names beside each workspace's token. */
enum SlackWorkspaces {
    /** The workspace names that have a stored token entry. */
    static func names(in secrets: SecretStore) -> [String] {
        guard let text = secrets.get(SecretName.slackWorkspaces), let data = text.data(using: .utf8),
              let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return names
    }

    /** Stores a token under a workspace name and remembers the name. */
    static func save(token: String, workspace: String, in secrets: SecretStore) throws {
        let name = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        try secrets.set(token, for: SecretName.slackToken(workspace: name))
        var names = Self.names(in: secrets)
        if !names.contains(name) { names.append(name) }
        try write(names, in: secrets)
    }

    /** Removes a workspace and its token. */
    static func remove(workspace: String, from secrets: SecretStore) throws {
        secrets.remove(SecretName.slackToken(workspace: workspace))
        try write(names(in: secrets).filter { $0 != workspace }, in: secrets)
    }

    private static func write(_ names: [String], in secrets: SecretStore) throws {
        let data = try JSONEncoder().encode(names)
        try secrets.set(String(decoding: data, as: UTF8.self), for: SecretName.slackWorkspaces)
    }
}
