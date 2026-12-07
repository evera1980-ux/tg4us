import Foundation

enum TranslationTargetLanguage: String, CaseIterable, Identifiable {
    case zhHans = "简体中文"
    case en = "English"
    case ja = "日本語"
    case ko = "한국어"
    case zhHant = "繁體中文"

    var id: String { rawValue }

    var promptName: String {
        switch self {
        case .zhHans: return "Simplified Chinese (简体中文)"
        case .en: return "English"
        case .ja: return "Japanese (日本語)"
        case .ko: return "Korean (한국어)"
        case .zhHant: return "Traditional Chinese (繁體中文)"
        }
    }
}

@MainActor
final class TranslationService: ObservableObject {
    static let shared = TranslationService()

    private enum Keys {
        static let targetLanguage = "tg4us_translation_target_language"
    }

    @Published var targetLanguage: TranslationTargetLanguage {
        didSet {
            UserDefaults.standard.set(targetLanguage.rawValue, forKey: Keys.targetLanguage)
        }
    }

    @Published private(set) var translations: [String: String] = [:]
    @Published private(set) var translatingKeys: Set<String> = []
    @Published private(set) var hiddenKeys: Set<String> = []
    @Published private(set) var errors: [String: String] = [:]

    private let router = SmartAIRouter()
    private let db = MemoryDatabase.shared

    private init() {
        if let savedLang = UserDefaults.standard.string(forKey: Keys.targetLanguage),
           let lang = TranslationTargetLanguage(rawValue: savedLang) {
            self.targetLanguage = lang
        } else {
            self.targetLanguage = .zhHans
        }
    }

    func cacheKey(chatId: Int64, messageId: Int64, language: TranslationTargetLanguage? = nil) -> String {
        let lang = language ?? targetLanguage
        return "\(chatId)_\(messageId)_\(lang.rawValue)"
    }

    func loadCachedTranslations(forChatId chatId: Int64) {
        let lang = targetLanguage
        guard let cached = try? db.fetchTranslations(forChatId: chatId, targetLanguage: lang.rawValue),
              !cached.isEmpty else {
            return
        }
        for (messageId, text) in cached {
            let key = cacheKey(chatId: chatId, messageId: messageId, language: lang)
            if translations[key] == nil {
                translations[key] = text
            }
        }
    }

    func setTargetLanguage(_ language: TranslationTargetLanguage, forChatId chatId: Int64) {
        targetLanguage = language
        loadCachedTranslations(forChatId: chatId)
    }

    func translatedText(for message: MessageItem) -> String? {
        let key = cacheKey(chatId: message.chatId, messageId: message.id)
        guard !hiddenKeys.contains(key) else { return nil }
        return translations[key]
    }

    func hasCachedTranslation(for message: MessageItem) -> Bool {
        let key = cacheKey(chatId: message.chatId, messageId: message.id)
        return translations[key] != nil
    }

    func isTranslating(_ message: MessageItem) -> Bool {
        let key = cacheKey(chatId: message.chatId, messageId: message.id)
        return translatingKeys.contains(key)
    }

    func errorText(for message: MessageItem) -> String? {
        let key = cacheKey(chatId: message.chatId, messageId: message.id)
        return errors[key]
    }

    func toggleOrTranslate(message: MessageItem, config: AIConfig) {
        let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let key = cacheKey(chatId: message.chatId, messageId: message.id)
        if translations[key] != nil {
            if hiddenKeys.contains(key) {
                hiddenKeys.remove(key)
            } else {
                hiddenKeys.insert(key)
            }
            return
        }

        Task {
            await translateSingle(message: message, config: config)
        }
    }

    private func translateSingle(message: MessageItem, config: AIConfig, targetLang: TranslationTargetLanguage? = nil) async {
        let lang = targetLang ?? targetLanguage
        let key = cacheKey(chatId: message.chatId, messageId: message.id, language: lang)
        let sourceText = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceText.isEmpty else { return }
        guard !translatingKeys.contains(key) else { return }

        translatingKeys.insert(key)
        errors[key] = nil
        hiddenKeys.remove(key)

        defer {
            translatingKeys.remove(key)
        }

        let systemPrompt = """
        You are a professional translator. Translate the user's message naturally and accurately into \(lang.promptName).
        Rules:
        - Output ONLY the translated text without explanations, prefixes, or surrounding quotes.
        - Preserve URLs, @mentions, numbers, emojis, and line breaks.
        - If the message is already in \(lang.promptName), return it cleanly as-is.
        """

        do {
            let result = try await router.completeWithRouting(
                task: .fastSummary,
                config: config,
                messages: [
                    .init(role: "system", content: systemPrompt),
                    .init(role: "user", content: sourceText)
                ],
                temperature: 0.1,
                jsonMode: false
            )
            let cleaned = result.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                translations[key] = cleaned
                try? db.saveTranslation(
                    chatId: message.chatId,
                    messageId: message.id,
                    targetLanguage: lang.rawValue,
                    translatedText: cleaned
                )
            }
        } catch {
            errors[key] = error.localizedDescription
        }
    }
}
