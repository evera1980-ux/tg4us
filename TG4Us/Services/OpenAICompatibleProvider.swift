import AVFoundation
import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum AIProviderError: LocalizedError {
    case invalidURL
    case missingAPIKey
    case httpError(statusCode: Int, body: String)
    case emptyResponse
    case invalidJSON(String)

    var isTransient: Bool {
        switch self {
        case .httpError(let code, _):
            return code == 429 || (500...599).contains(code)
        case .emptyResponse:
            return true
        default:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid API Base URL."
        case .missingAPIKey:
            return "API Key is missing. Please configure it in AI Settings."
        case .httpError(let code, let body):
            return "HTTP \(code): \(body)"
        case .emptyResponse:
            return "Model returned an empty response."
        case .invalidJSON(let raw):
            return "Failed to parse JSON response: \(raw.prefix(200))"
        }
    }
}

enum ImageCompressor {
    static func compressedJPEGDataURL(from fileURL: URL, maxDimension: CGFloat = 1024, quality: CGFloat = 0.72) -> String? {
        #if os(iOS)
        guard let image = UIImage(contentsOfFile: fileURL.path) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let targetSize = CGSize(width: size.width * scale, height: size.height * scale)

        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let jpegData = resized.jpegData(compressionQuality: quality) else { return nil }
        return "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        #elseif os(macOS)
        guard let image = NSImage(contentsOfFile: fileURL.path) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let targetSize = NSSize(width: round(size.width * scale), height: round(size.height * scale))

        let resized = NSImage(size: targetSize)
        resized.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
        resized.unlockFocus()

        guard let tiffData = resized.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            return nil
        }
        return "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        #endif
    }

    static func extractVideoKeyframeJPEGDataURL(from videoURL: URL, maxDimension: CGFloat = 1024, quality: CGFloat = 0.72) -> String? {
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        guard let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) else {
            return nil
        }
        #if os(iOS)
        let image = UIImage(cgImage: cgImage)
        guard let jpegData = image.jpegData(compressionQuality: quality) else { return nil }
        return "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        #elseif os(macOS)
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            return nil
        }
        return "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        #endif
    }
}

struct OpenAICompatibleProvider {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    enum ContentPart: Encodable {
        case text(String)
        case imageURL(String)

        private enum CodingKeys: String, CodingKey {
            case type
            case text
            case imageUrl = "image_url"
        }

        private struct ImageURLPayload: Encodable {
            let url: String
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .text(let str):
                try container.encode("text", forKey: .type)
                try container.encode(str, forKey: .text)
            case .imageURL(let url):
                try container.encode("image_url", forKey: .type)
                try container.encode(ImageURLPayload(url: url), forKey: .imageUrl)
            }
        }
    }

    enum MessageContentPayload: Encodable {
        case text(String)
        case parts([ContentPart])

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .text(let str):
                try container.encode(str)
            case .parts(let parts):
                try container.encode(parts)
            }
        }
    }

    struct ChatMessage: Encodable {
        let role: String
        let content: MessageContentPayload

        init(role: String, content: String) {
            self.role = role
            self.content = .text(content)
        }

        init(role: String, parts: [ContentPart]) {
            self.role = role
            self.content = .parts(parts)
        }
    }

    private struct RequestBody: Encodable {
        let model: String
        let messages: [ChatMessage]
        let temperature: Double
        let responseFormat: ResponseFormat?

        struct ResponseFormat: Encodable {
            let type: String
        }

        enum CodingKeys: String, CodingKey {
            case model
            case messages
            case temperature
            case responseFormat = "response_format"
        }
    }

    private struct ResponseBody: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message
        }
        let choices: [Choice]
    }

    func complete(
        config: AIConfig,
        messages: [ChatMessage],
        temperature: Double = 0.2,
        jsonMode: Bool = false
    ) async throws -> String {
        let trimmedBase = config.baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard let base = URL(string: trimmedBase) else {
            throw AIProviderError.invalidURL
        }

        let endpointString: String
        if trimmedBase.hasSuffix("/chat/completions") {
            endpointString = trimmedBase
        } else if base.path.isEmpty || base.path == "/" {
            endpointString = "\(trimmedBase)/v1/chat/completions"
        } else {
            endpointString = "\(trimmedBase)/chat/completions"
        }

        guard let url = URL(string: endpointString) else {
            throw AIProviderError.invalidURL
        }

        let isLocalhost = url.host == "localhost" || url.host == "127.0.0.1"
        let trimmedKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty && !isLocalhost {
            throw AIProviderError.missingAPIKey
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }

        let body = RequestBody(
            model: config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            messages: messages,
            temperature: temperature,
            responseFormat: jsonMode ? .init(type: "json_object") : nil
        )
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AIProviderError.emptyResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let errorText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw AIProviderError.httpError(statusCode: httpResponse.statusCode, body: errorText)
        }

        let decoded = try JSONDecoder().decode(ResponseBody.self, from: data)
        guard let content = decoded.choices.first?.message.content, !content.isEmpty else {
            throw AIProviderError.emptyResponse
        }
        return content
    }

    static func extractJSONObject(from raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip <think>...</think> reasoning blocks if present
        if let thinkRegex = try? NSRegularExpression(pattern: "<think>[\\s\\S]*?</think>", options: [.caseInsensitive]) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = thinkRegex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Strip markdown code fences if present
        if let fenceStart = cleaned.range(of: "```json", options: .caseInsensitive) ?? cleaned.range(of: "```") {
            let afterStart = cleaned[fenceStart.upperBound...]
            if let fenceEnd = afterStart.range(of: "```") {
                cleaned = String(afterStart[..<fenceEnd.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if cleaned.hasPrefix("{") && cleaned.hasSuffix("}") {
            return cleaned
        }
        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}"),
           start <= end {
            return String(cleaned[start...end])
        }
        return cleaned
    }

    // MARK: - Embeddings

    enum EmbeddingInputType: String {
        case passage
        case query
    }

    private struct EmbeddingRequestBody: Encodable {
        let model: String
        let input: String
        let encodingFormat: String?
        let inputType: String?

        enum CodingKeys: String, CodingKey {
            case model
            case input
            case encodingFormat = "encoding_format"
            case inputType = "input_type"
        }
    }

    private struct EmbeddingResponseBody: Decodable {
        struct Item: Decodable {
            let embedding: [Float]
        }
        let data: [Item]
    }

    func embed(
        config: AIConfig,
        text: String,
        inputType: EmbeddingInputType = .passage
    ) async throws -> [Float] {
        let embedModel = config.embeddingModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !embedModel.isEmpty else {
            throw AIProviderError.emptyResponse
        }

        let trimmedBase = config.baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard let base = URL(string: trimmedBase) else {
            throw AIProviderError.invalidURL
        }

        let endpointString: String
        if trimmedBase.hasSuffix("/embeddings") {
            endpointString = trimmedBase
        } else if base.path.isEmpty || base.path == "/" {
            endpointString = "\(trimmedBase)/v1/embeddings"
        } else {
            endpointString = "\(trimmedBase)/embeddings"
        }

        guard let url = URL(string: endpointString) else {
            throw AIProviderError.invalidURL
        }

        let isLocalhost = url.host == "localhost" || url.host == "127.0.0.1"
        let trimmedKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty && !isLocalhost {
            throw AIProviderError.missingAPIKey
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }

        let isNvidia = url.host?.contains("nvidia.com") == true
        let body = EmbeddingRequestBody(
            model: embedModel,
            input: String(text.prefix(4000)),
            encodingFormat: isNvidia ? "float" : nil,
            inputType: isNvidia ? inputType.rawValue : nil
        )
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AIProviderError.emptyResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let errorText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw AIProviderError.httpError(statusCode: httpResponse.statusCode, body: errorText)
        }

        let decoded = try JSONDecoder().decode(EmbeddingResponseBody.self, from: data)
        guard let vector = decoded.data.first?.embedding, !vector.isEmpty else {
            throw AIProviderError.emptyResponse
        }
        return vector
    }
}
