import Foundation
import Security

enum AIConfigStore {
    private static let providerKindKey = "tg4us.ai.providerKind"
    private static let baseURLKey = "tg4us.ai.baseURL"
    private static let modelKey = "tg4us.ai.model"
    private static let embeddingModelKey = "tg4us.ai.embeddingModel"
    private static let autoRoutingKey = "tg4us.ai.useAutoRouting"
    private static let keychainService = "com.tg4us.client.ai"
    private static let keychainAccount = "openai_compatible_api_key"

    static func load() -> AIConfig {
        let defaults = UserDefaults.standard
        let kindRaw = defaults.string(forKey: providerKindKey) ?? AIConfig.default.providerKind.rawValue
        let providerKind = AIProviderKind(rawValue: kindRaw) ?? .nvidiaNIM
        let baseURL = defaults.string(forKey: baseURLKey) ?? AIConfig.default.baseURL
        let model = defaults.string(forKey: modelKey) ?? AIConfig.default.model
        let embeddingModel = defaults.string(forKey: embeddingModelKey) ?? AIConfig.default.embeddingModel
        let useAutoRouting = defaults.object(forKey: autoRoutingKey) as? Bool ?? AIConfig.default.useAutoRouting
        let apiKey = loadAPIKeyFromKeychain() ?? ""
        return AIConfig(
            providerKind: providerKind,
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            embeddingModel: embeddingModel,
            useAutoRouting: useAutoRouting
        )
    }

    static func save(_ config: AIConfig) {
        let defaults = UserDefaults.standard
        defaults.set(config.providerKind.rawValue, forKey: providerKindKey)
        defaults.set(config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: baseURLKey)
        defaults.set(config.model.trimmingCharacters(in: .whitespacesAndNewlines), forKey: modelKey)
        defaults.set(config.embeddingModel.trimmingCharacters(in: .whitespacesAndNewlines), forKey: embeddingModelKey)
        defaults.set(config.useAutoRouting, forKey: autoRoutingKey)
        saveAPIKeyToKeychain(config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Keychain

    private static func saveAPIKeyToKeychain(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)

        guard !key.isEmpty, let data = key.data(using: .utf8) else { return }
        var insert = query
        insert[kSecValueData as String] = data
        SecItemAdd(insert as CFDictionary, nil)
    }

    private static func loadAPIKeyFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
