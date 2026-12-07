import Foundation

struct APICredentials: Equatable {
    var apiId: Int
    var apiHash: String

    var isValid: Bool {
        apiId > 0 && !apiHash.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum CredentialsStore {
    private static let apiIdKey = "tg4us.telegram.apiId"
    private static let apiHashKey = "tg4us.telegram.apiHash"

    static func load() -> APICredentials? {
        let defaults = UserDefaults.standard
        let apiId = defaults.integer(forKey: apiIdKey)
        let apiHash = defaults.string(forKey: apiHashKey) ?? ""
        let creds = APICredentials(apiId: apiId, apiHash: apiHash)
        return creds.isValid ? creds : nil
    }

    static func save(_ credentials: APICredentials) {
        let defaults = UserDefaults.standard
        defaults.set(credentials.apiId, forKey: apiIdKey)
        defaults.set(credentials.apiHash.trimmingCharacters(in: .whitespacesAndNewlines), forKey: apiHashKey)
    }

    static func clear() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: apiIdKey)
        defaults.removeObject(forKey: apiHashKey)
    }
}
