import Foundation

/// Tracks unavailable models (10-minute circuit breaker) and last-known-good models per task.
actor ModelAvailabilityTracker {
    static let shared = ModelAvailabilityTracker()

    private let cooldownDuration: TimeInterval = 10 * 60 // 10 minutes
    private var cooldownUntilByModel: [String: Foundation.Date] = [:]
    private var lastWorkingChatModelByTask: [String: String] = [:]
    private var lastWorkingEmbeddingModel: String?

    func markFailed(model: String, reason: String) {
        let until = Foundation.Date().addingTimeInterval(cooldownDuration)
        cooldownUntilByModel[model] = until
        AILogger.shared.log("WARN", "[CircuitBreaker] \(model) marked unavailable for 10m. reason=\(reason)")
    }

    func markSucceeded(model: String, task: AITaskKind) {
        cooldownUntilByModel.removeValue(forKey: model)
        lastWorkingChatModelByTask[task.rawValue] = model
    }

    func markEmbeddingSucceeded(model: String) {
        cooldownUntilByModel.removeValue(forKey: model)
        lastWorkingEmbeddingModel = model
    }

    func isInCooldown(_ model: String) -> Bool {
        guard let until = cooldownUntilByModel[model] else { return false }
        if Foundation.Date() < until {
            return true
        }
        cooldownUntilByModel.removeValue(forKey: model)
        return false
    }

    func orderedCandidates(baseCandidates: [String], task: AITaskKind) -> (candidates: [String], skippedPrimary: String?) {
        let primary = baseCandidates.first
        let available = baseCandidates.filter { !isInCooldown($0) }
        var pool = available.isEmpty ? baseCandidates : available

        // Prioritize the last working model for this task if it is healthy
        if let lastGood = lastWorkingChatModelByTask[task.rawValue],
           !isInCooldown(lastGood),
           let idx = pool.firstIndex(of: lastGood),
           idx > 0 {
            pool.remove(at: idx)
            pool.insert(lastGood, at: 0)
        }

        let skippedPrimary: String?
        if let primary, let first = pool.first, first != primary, isInCooldown(primary) {
            skippedPrimary = primary
        } else {
            skippedPrimary = nil
        }

        return (pool, skippedPrimary)
    }

    func orderedEmbeddingCandidates(baseCandidates: [String]) -> [String] {
        let available = baseCandidates.filter { !isInCooldown($0) }
        var pool = available.isEmpty ? baseCandidates : available

        if let lastGood = lastWorkingEmbeddingModel,
           !isInCooldown(lastGood),
           let idx = pool.firstIndex(of: lastGood),
           idx > 0 {
            pool.remove(at: idx)
            pool.insert(lastGood, at: 0)
        }
        return pool
    }
}

struct SmartAIRouter {
    private let provider = OpenAICompatibleProvider()
    private let logger = AILogger.shared
    private let tracker = ModelAvailabilityTracker.shared

    func completeWithRouting(
        task: AITaskKind,
        config: AIConfig,
        messages: [OpenAICompatibleProvider.ChatMessage],
        temperature: Double = 0.2,
        jsonMode: Bool = false,
        maxRetriesPerModel: Int = 2,
        validator: ((String) throws -> Void)? = nil,
        onStatus: (@MainActor (ModelCallBanner) -> Void)? = nil
    ) async throws -> (content: String, usedModel: String, switchedFrom: String?) {
        let baseCandidates: [String]
        if config.providerKind == .nvidiaNIM && config.useAutoRouting {
            baseCandidates = NvidiaModelCatalog.candidates(for: task, preferredModel: nil)
        } else {
            baseCandidates = [config.model.trimmingCharacters(in: .whitespacesAndNewlines)]
        }

        let (candidates, skippedPrimary) = await tracker.orderedCandidates(baseCandidates: baseCandidates, task: task)
        let primaryModel = skippedPrimary ?? candidates.first ?? config.model
        var lastError: Error = AIProviderError.emptyResponse

        if let skippedPrimary {
            logger.log("INFO", "[\(task.rawValue)] Skipping \(skippedPrimary) (in 10m cooldown), starting with \(candidates.first ?? "")")
        }

        for (index, candidateModel) in candidates.enumerated() {
            let switchedFrom: String? = (index > 0 || skippedPrimary != nil) ? primaryModel : nil
            if let onStatus {
                await onStatus(ModelCallBanner(
                    taskName: task.rawValue,
                    activeModel: candidateModel,
                    fallbackFromModel: switchedFrom,
                    isRunning: true,
                    note: nil
                ))
            }

            var attemptConfig = config
            attemptConfig.model = candidateModel
            var modelSucceeded = false

            for attempt in 0...maxRetriesPerModel {
                let start = CFAbsoluteTimeGetCurrent()
                do {
                    if attempt > 0 {
                        let delaySeconds = UInt64(1 << (attempt - 1)) // 1s, 2s
                        logger.log("WARN", "[\(task.rawValue)] Retrying \(candidateModel) (attempt \(attempt + 1)) after \(delaySeconds)s...")
                        try await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                    }

                    let output = try await provider.complete(
                        config: attemptConfig,
                        messages: messages,
                        temperature: temperature,
                        jsonMode: jsonMode
                    )
                    try validator?(output)
                    let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                    logger.log("INFO", "[\(task.rawValue)] Success model=\(candidateModel) elapsed=\(elapsedMs)ms switchedFrom=\(switchedFrom ?? "none")")

                    await tracker.markSucceeded(model: candidateModel, task: task)
                    modelSucceeded = true

                    if let onStatus {
                        await onStatus(ModelCallBanner(
                            taskName: task.rawValue,
                            activeModel: candidateModel,
                            fallbackFromModel: switchedFrom,
                            isRunning: false,
                            note: nil
                        ))
                    }
                    return (output, candidateModel, switchedFrom)
                } catch {
                    let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                    lastError = error
                    logger.log("ERROR", "[\(task.rawValue)] Failed model=\(candidateModel) attempt=\(attempt + 1) elapsed=\(elapsedMs)ms err=\(error.localizedDescription)")

                    let shouldRetry = isTransientError(error) && attempt < maxRetriesPerModel
                    if !shouldRetry {
                        break
                    }
                }
            }

            if !modelSucceeded {
                await tracker.markFailed(model: candidateModel, reason: lastError.localizedDescription)
            }
        }

        throw lastError
    }

    func embedWithRouting(
        config: AIConfig,
        text: String,
        inputType: OpenAICompatibleProvider.EmbeddingInputType
    ) async throws -> [Float] {
        let baseCandidates: [String]
        if config.providerKind == .nvidiaNIM && config.useAutoRouting {
            var list = NvidiaModelCatalog.embeddingFallbackChain
            let preferred = config.embeddingModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !preferred.isEmpty, !list.contains(preferred) {
                list.insert(preferred, at: 0)
            }
            baseCandidates = list
        } else {
            baseCandidates = [config.embeddingModel.trimmingCharacters(in: .whitespacesAndNewlines)]
        }

        let candidates = await tracker.orderedEmbeddingCandidates(baseCandidates: baseCandidates)

        var lastError: Error = AIProviderError.emptyResponse
        for model in candidates where !model.isEmpty {
            var attemptConfig = config
            attemptConfig.embeddingModel = model
            do {
                let vec = try await provider.embed(config: attemptConfig, text: text, inputType: inputType)
                await tracker.markEmbeddingSucceeded(model: model)
                return vec
            } catch {
                logger.log("WARN", "[Embedding] Failed model=\(model) err=\(error.localizedDescription)")
                await tracker.markFailed(model: model, reason: error.localizedDescription)
                lastError = error
                continue
            }
        }
        throw lastError
    }

    private func isTransientError(_ error: Error) -> Bool {
        if let aiErr = error as? AIProviderError {
            return aiErr.isTransient
        }
        if let urlErr = error as? URLError {
            // Avoid burning multiple full timeouts on the same hung model; switch fallback immediately.
            return urlErr.code != .timedOut
        }
        return false
    }
}
