import Foundation

enum AIProviderKind: String, Codable, CaseIterable, Identifiable {
    case nvidiaNIM = "nvidia_nim"
    case openAI = "openai"
    case deepSeek = "deepseek"
    case ollama = "ollama"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .nvidiaNIM: return "NVIDIA NIM (默认)"
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        case .ollama: return "Local Ollama"
        case .custom: return "自定义 OpenAI 兼容"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .nvidiaNIM: return "https://integrate.api.nvidia.com/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .custom: return ""
        }
    }

    var defaultChatModel: String {
        switch self {
        case .nvidiaNIM: return "nvidia/nemotron-3-ultra-550b-a55b"
        case .openAI: return "gpt-4o-mini"
        case .deepSeek: return "deepseek-chat"
        case .ollama: return "qwen2.5:7b"
        case .custom: return ""
        }
    }

    var defaultEmbeddingModel: String {
        switch self {
        case .nvidiaNIM: return "nvidia/nemotron-3.5-embed-1b"
        case .openAI: return "text-embedding-3-small"
        case .deepSeek: return ""
        case .ollama: return "nomic-embed-text"
        case .custom: return ""
        }
    }
}

enum AITaskKind: String {
    case fastSummary = "快速总结"
    case memoryExtraction = "记忆抽取"
    case longContext = "超长上下文分析"
    case assistantQA = "助理问答"
    case vision = "多模态理解"
    case embedding = "向量生成"
}

enum NvidiaModelCatalog {
    /// Verified working NVIDIA NIM chat/multimodal/translation models (probed sequentially on 2026-12-07).
    static let verifiedAvailableChatModels: [String] = [
        "nvidia/nemotron-3-ultra-550b-a55b",
        "nvidia/nemotron-3.5-lightning-30b-a3b",
        "nvidia/nemotron-3.5-bolt-e4b",
        "minimaxai/minimax-m3.1-flash",
        "mistralai/mistral-large-4-1t-a52b",
        "stepfun-ai/step-5-preview",
        "nvidia/nemotron-3.5-super-vl-120b-a12b",
        "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning",
        "poolside/laguna-xs-2.1",
        "thinkingmachines/inkling-2-small",
        "nvidia/riva-translate-4b-instruct-v2"
    ]

    static let chatFallbackChains: [AITaskKind: [String]] = [
        .fastSummary: [
            "nvidia/nemotron-3-ultra-550b-a55b",
            "nvidia/nemotron-3.5-lightning-30b-a3b",
            "minimaxai/minimax-m3.1-flash",
            "nvidia/nemotron-3.5-bolt-e4b",
            "mistralai/mistral-large-4-1t-a52b"
        ],
        .memoryExtraction: [
            "nvidia/nemotron-3-ultra-550b-a55b",
            "nvidia/nemotron-3.5-lightning-30b-a3b",
            "mistralai/mistral-large-4-1t-a52b",
            "nvidia/nemotron-3.5-bolt-e4b",
            "minimaxai/minimax-m3.1-flash"
        ],
        .longContext: [
            "nvidia/nemotron-3-ultra-550b-a55b",
            "mistralai/mistral-large-4-1t-a52b",
            "stepfun-ai/step-5-preview",
            "nvidia/nemotron-3.5-lightning-30b-a3b"
        ],
        .assistantQA: [
            "nvidia/nemotron-3-ultra-550b-a55b",
            "mistralai/mistral-large-4-1t-a52b",
            "stepfun-ai/step-5-preview",
            "minimaxai/minimax-m3.1-flash",
            "nvidia/nemotron-3.5-lightning-30b-a3b"
        ],
        .vision: [
            "nvidia/nemotron-3.5-super-vl-120b-a12b",
            "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning",
            "nvidia/nemotron-3-ultra-550b-a55b"
        ]
    ]

    static let embeddingFallbackChain: [String] = [
        "nvidia/nemotron-3.5-embed-1b",
        "nvidia/nemotron-3.5-embed-8b",
        "snowflake/arctic-embed-l",
        "nvidia/llama-3.2-nv-embedqa-1b-v1"
    ]

    static func candidates(for task: AITaskKind, preferredModel: String?) -> [String] {
        var list = chatFallbackChains[task] ?? chatFallbackChains[.fastSummary]!
        if let preferred = preferredModel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty,
           !list.contains(preferred) {
            list.insert(preferred, at: 0)
        }
        return list
    }
}
