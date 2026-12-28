// INPUT: Raw model identifier string, token counts (uncached input, cache creation, cache read, output), and event timestamp.
// OUTPUT: Zero-regex normalized model display name and optional USD API-equivalent cost (strictly nil for unknown/local models).
// POS: High-throughput pricing & model normalization catalog in Sources/TokenMonitorCore/Models/ModelPricingCatalog.swift.

import Foundation

public struct ModelRatePerMillion: Equatable, Sendable {
    public let inputUSD: Double
    public let cacheWriteUSD: Double
    public let cacheReadUSD: Double
    public let outputUSD: Double
    public let shortLabel: String
    public let family: String

    public init(
        inputUSD: Double, cacheWriteUSD: Double? = nil, cacheReadUSD: Double,
        outputUSD: Double, shortLabel: String, family: String
    ) {
        self.inputUSD = inputUSD
        self.cacheWriteUSD = cacheWriteUSD ?? inputUSD
        self.cacheReadUSD = cacheReadUSD
        self.outputUSD = outputUSD
        self.shortLabel = shortLabel
        self.family = family
    }

    @inline(__always)
    public func estimateUSD(uncachedInput: Int, cacheCreation: Int = 0, cacheRead: Int, output: Int) -> Double {
        (Double(max(0, uncachedInput)) * inputUSD
            + Double(max(0, cacheCreation)) * cacheWriteUSD
            + Double(max(0, cacheRead)) * cacheReadUSD
            + Double(max(0, output)) * outputUSD) * 1e-6
    }
}

public enum ModelPricingCatalog {
    // 2026-12-01T00:00:00Z promotional boundary for Gemini 4 Carbon / Argon
    private static let dec2026Epoch: TimeInterval = 1_796_083_200

    private static let cacheLock = NSLock()
    private static var rateCachePre: [String: ModelRatePerMillion?] = [:]
    private static var rateCachePost: [String: ModelRatePerMillion?] = [:]

    /// Fast zero-regex model key normalization (ASCII lowercase, trim, drop ` · ...`, drop `models/`, strip `-YYYYMMDD` suffix).
    public static func cleanModelKey(_ raw: String) -> String {
        var bytes = Array(raw.utf8)
        var s = 0
        var e = bytes.count
        while s < e && (bytes[s] == 0x20 || bytes[s] == 0x09 || bytes[s] == 0x0A || bytes[s] == 0x0D) { s += 1 }
        while e > s && (bytes[e - 1] == 0x20 || bytes[e - 1] == 0x09 || bytes[e - 1] == 0x0A || bytes[e - 1] == 0x0D) { e -= 1 }
        guard s < e else { return "" }

        // Lowercase ASCII in-place & stop before " · " (0x20 0xC2 0xB7 0x20)
        var i = s
        while i < e {
            if i + 3 < e && bytes[i] == 0x20 && bytes[i + 1] == 0xC2 && bytes[i + 2] == 0xB7 && bytes[i + 3] == 0x20 {
                e = i
                break
            }
            let b = bytes[i]
            if b >= 0x41 && b <= 0x5A { bytes[i] = b &+ 32 }
            i += 1
        }

        // Strip "models/" prefix (7 bytes)
        if e - s >= 7 && bytes[s] == 0x6D && bytes[s+1] == 0x6F && bytes[s+2] == 0x64
            && bytes[s+3] == 0x65 && bytes[s+4] == 0x6C && bytes[s+5] == 0x73 && bytes[s+6] == 0x2F {
            s += 7
        }

        // Strip trailing `-YYYYMMDD` (9 bytes: '-' followed by 8 ASCII digits)
        if e - s >= 9 && bytes[e - 9] == 0x2D {
            var allDigits = true
            for k in (e - 8)..<e where bytes[k] < 0x30 || bytes[k] > 0x39 {
                allDigits = false; break
            }
            if allDigits { e -= 9 }
        }
        return s < e ? String(decoding: bytes[s..<e], as: UTF8.self) : ""
    }

    public static func rate(for rawModel: String, at timestamp: Date = Date()) -> ModelRatePerMillion? {
        let isPost = timestamp.timeIntervalSince1970 >= dec2026Epoch
        cacheLock.lock()
        let cached = isPost ? rateCachePost[rawModel] : rateCachePre[rawModel]
        cacheLock.unlock()
        if let cached { return cached }

        let resolved = computeRate(key: cleanModelKey(rawModel), isPostDec2026: isPost)
        cacheLock.lock()
        if isPost {
            if rateCachePost.count > 2048 { rateCachePost.removeAll(keepingCapacity: true) }
            rateCachePost[rawModel] = resolved
        } else {
            if rateCachePre.count > 2048 { rateCachePre.removeAll(keepingCapacity: true) }
            rateCachePre[rawModel] = resolved
        }
        cacheLock.unlock()
        return resolved
    }

    private static let localMarkers = [":", "ollama", "local", "qwen", "llama", "deepseek", "glm"]

    private static func computeRate(key: String, isPostDec2026: Bool) -> ModelRatePerMillion? {
        guard !key.isEmpty, !localMarkers.contains(where: { key.contains($0) }) else { return nil }

        // Gemini / Antigravity
        if key.contains("carbon") || key.contains("argon") || key == "gemini-pro-orchestrator" {
            let label = key.contains("orchestrator") ? "Orchestrator Carbon" : (key.contains("argon") ? "Gemini 4 Argon" : "Gemini 4 Carbon")
            return ModelRatePerMillion(inputUSD: isPostDec2026 ? 4 : 2, cacheReadUSD: isPostDec2026 ? 0.2 : 0.1, outputUSD: isPostDec2026 ? 20 : 10, shortLabel: label, family: "Gemini")
        }
        if key.contains("neon") { return .init(inputUSD: 3.00, cacheReadUSD: 0.15, outputUSD: 15.00, shortLabel: "Gemini 4 Neon", family: "Gemini") }
        if key.contains("hydrogen") || key == "gemini-flash-worker-agy" { return .init(inputUSD: 1.50, cacheReadUSD: 0.075, outputUSD: 7.50, shortLabel: "Gemini 4 Hydrogen", family: "Gemini") }
        if key.contains("helix") || key.contains("helium") { return .init(inputUSD: 0.30, cacheReadUSD: 0.015, outputUSD: 2.50, shortLabel: "Gemini 4 Helix", family: "Gemini") }
        if key.contains("gemini-3.8-flash-low") || key.contains("gemini-3.7-flash-low") || key.contains("gemini-3.6-flash-low") {
            return .init(inputUSD: 0.30, cacheReadUSD: 0.03, outputUSD: 2.50, shortLabel: "Gemini 3.8 Flash Low", family: "Gemini")
        }
        if key.contains("gemini-3.8-flash") || key.contains("gemini-3.7-flash") || key.contains("gemini-3.6-flash") {
            return .init(inputUSD: 0.75, cacheReadUSD: 0.075, outputUSD: 3.75, shortLabel: "Gemini 3.8 Flash", family: "Gemini")
        }
        if key.contains("gemini-3.5-flash-lite") || key.contains("gemini-3.1-flash-lite") { return .init(inputUSD: 0.25, cacheReadUSD: 0.025, outputUSD: 1.50, shortLabel: "Gemini Flash Lite", family: "Gemini") }
        if key.contains("gemini-3.5-flash") { return .init(inputUSD: 1.50, cacheReadUSD: 0.15, outputUSD: 9.00, shortLabel: "Gemini 3.5 Flash", family: "Gemini") }
        if key.contains("gemini-3.1-pro") || key.contains("gemini-pro") { return .init(inputUSD: 2.00, cacheReadUSD: 0.20, outputUSD: 12.00, shortLabel: "Gemini 3.1 Pro", family: "Gemini") }
        if key.contains("gemini-2.5-pro") { return .init(inputUSD: 1.25, cacheReadUSD: 0.125, outputUSD: 10.00, shortLabel: "Gemini 2.5 Pro", family: "Gemini") }
        if key.contains("gemini-2.5-flash-lite") { return .init(inputUSD: 0.10, cacheReadUSD: 0.01, outputUSD: 0.40, shortLabel: "Gemini 2.5 Flash Lite", family: "Gemini") }
        if key.contains("gemini-2.5-flash") || key.contains("gemini-3-flash") { return .init(inputUSD: 0.50, cacheReadUSD: 0.05, outputUSD: 3.00, shortLabel: "Gemini Flash", family: "Gemini") }

        // Claude
        if key.contains("claude-fable-5-2") { return .init(inputUSD: 8.00, cacheWriteUSD: 10.00, cacheReadUSD: 0.20, outputUSD: 40.00, shortLabel: "Claude Fable 5.2", family: "Claude") }
        if key.contains("claude-fable") { return .init(inputUSD: 10.00, cacheWriteUSD: 12.50, cacheReadUSD: 0.25, outputUSD: 50.00, shortLabel: "Claude Fable 5", family: "Claude") }
        if key.contains("opus-5-5") || key.contains("opus-5.5") { return .init(inputUSD: 4.00, cacheWriteUSD: 5.00, cacheReadUSD: 0.20, outputUSD: 20.00, shortLabel: "Claude Opus 5.5", family: "Claude") }
        if key.contains("claude-opus") || key.contains("claude-3-opus") { return .init(inputUSD: 5.00, cacheWriteUSD: 6.25, cacheReadUSD: 0.50, outputUSD: 25.00, shortLabel: "Claude Opus", family: "Claude") }
        if key.contains("sonnet-5-5") || key.contains("sonnet-5.5") { return .init(inputUSD: 2.00, cacheWriteUSD: 2.50, cacheReadUSD: 0.10, outputUSD: 10.00, shortLabel: "Claude Sonnet 5.5", family: "Claude") }
        if key.contains("sonnet-5") { return .init(inputUSD: 2.00, cacheWriteUSD: 2.50, cacheReadUSD: 0.20, outputUSD: 10.00, shortLabel: "Claude Sonnet 5", family: "Claude") }
        if key.contains("claude-sonnet") || key.contains("sonnet-4") || key.contains("3-7-sonnet") || key.contains("3-5-sonnet") {
            return .init(inputUSD: 3.00, cacheWriteUSD: 3.75, cacheReadUSD: 0.30, outputUSD: 15.00, shortLabel: "Claude Sonnet 4.6", family: "Claude")
        }
        if key.contains("haiku-5-5") || key.contains("haiku-5.5") { return .init(inputUSD: 0.10, cacheWriteUSD: 0.125, cacheReadUSD: 0.01, outputUSD: 0.50, shortLabel: "Claude Haiku 5.5", family: "Claude") }
        if key.contains("haiku") { return .init(inputUSD: 1.00, cacheWriteUSD: 1.25, cacheReadUSD: 0.10, outputUSD: 5.00, shortLabel: "Claude Haiku 4.5", family: "Claude") }

        // OpenAI / ChatGPT / Codex
        if key.contains("gpt-6") {
            if key.contains("astra") { return .init(inputUSD: 8.00, cacheReadUSD: 0.40, outputUSD: 40.00, shortLabel: "GPT-6 Astra", family: "OpenAI") }
            if key.contains("sol") { return .init(inputUSD: 2.00, cacheReadUSD: 0.10, outputUSD: 10.00, shortLabel: "GPT-6 Sol", family: "OpenAI") }
            if key.contains("terra") { return .init(inputUSD: 1.00, cacheReadUSD: 0.05, outputUSD: 5.00, shortLabel: "GPT-6 Terra", family: "OpenAI") }
            if key.contains("luna") { return .init(inputUSD: 0.10, cacheReadUSD: 0.01, outputUSD: 0.50, shortLabel: "GPT-6 Luna", family: "OpenAI") }
        }
        if key.contains("gpt-5.6-terra") { return .init(inputUSD: 2.00, cacheReadUSD: 0.20, outputUSD: 12.00, shortLabel: "GPT-5.6 Terra", family: "OpenAI") }
        if key.contains("gpt-5.6-luna") { return .init(inputUSD: 0.20, cacheReadUSD: 0.02, outputUSD: 1.20, shortLabel: "GPT-5.6 Luna", family: "OpenAI") }
        if key.contains("gpt-5.6") { return .init(inputUSD: 4.00, cacheReadUSD: 0.40, outputUSD: 20.00, shortLabel: "GPT-5.6", family: "OpenAI") }
        if key.contains("gpt-5.5") { return .init(inputUSD: 5.00, cacheReadUSD: 0.50, outputUSD: 30.00, shortLabel: "GPT-5.5", family: "OpenAI") }
        if key.contains("gpt-5.4-mini") { return .init(inputUSD: 0.75, cacheReadUSD: 0.075, outputUSD: 4.50, shortLabel: "GPT-5.4 Mini", family: "OpenAI") }
        if key.contains("gpt-5.4-nano") { return .init(inputUSD: 0.20, cacheReadUSD: 0.02, outputUSD: 1.25, shortLabel: "GPT-5.4 Nano", family: "OpenAI") }
        if key.contains("gpt-5.4") { return .init(inputUSD: 2.50, cacheReadUSD: 0.25, outputUSD: 15.00, shortLabel: "GPT-5.4", family: "OpenAI") }
        if key.contains("gpt-5.3") || key.contains("gpt-5.2") || key.contains("codex") {
            return .init(inputUSD: 1.75, cacheReadUSD: 0.175, outputUSD: 14.00, shortLabel: key.contains("codex") ? "Codex" : "GPT-5.2", family: "OpenAI")
        }
        if key.contains("gpt-5-mini") { return .init(inputUSD: 0.25, cacheReadUSD: 0.025, outputUSD: 2.00, shortLabel: "GPT-5 Mini", family: "OpenAI") }
        if key.contains("gpt-5-nano") { return .init(inputUSD: 0.05, cacheReadUSD: 0.005, outputUSD: 0.40, shortLabel: "GPT-5 Nano", family: "OpenAI") }
        if key.contains("gpt-5") { return .init(inputUSD: 1.25, cacheReadUSD: 0.125, outputUSD: 10.00, shortLabel: "GPT-5", family: "OpenAI") }
        if key.contains("gpt-4.1-mini") { return .init(inputUSD: 0.40, cacheReadUSD: 0.10, outputUSD: 1.60, shortLabel: "GPT-4.1 Mini", family: "OpenAI") }
        if key.contains("gpt-4.1") || key == "o3" || key.hasPrefix("o3-2") { return .init(inputUSD: 2.00, cacheReadUSD: 0.50, outputUSD: 8.00, shortLabel: key.hasPrefix("o3") ? "o3" : "GPT-4.1", family: "OpenAI") }
        if key.contains("o4-mini") || key.contains("o3-mini") { return .init(inputUSD: 1.10, cacheReadUSD: 0.275, outputUSD: 4.40, shortLabel: key.contains("o4") ? "o4-mini" : "o3-mini", family: "OpenAI") }
        if key.contains("gpt-4o-mini") { return .init(inputUSD: 0.15, cacheReadUSD: 0.075, outputUSD: 0.60, shortLabel: "GPT-4o Mini", family: "OpenAI") }
        if key.contains("gpt-4o") { return .init(inputUSD: 2.50, cacheReadUSD: 1.25, outputUSD: 10.00, shortLabel: "GPT-4o", family: "OpenAI") }
        return nil
    }

    public static func estimateCostUSD(
        model: String, uncachedInputTokens: Int, cacheCreationTokens: Int = 0,
        cacheReadTokens: Int, outputTokens: Int, at timestamp: Date = Date()
    ) -> Double? {
        rate(for: model, at: timestamp)?.estimateUSD(
            uncachedInput: uncachedInputTokens, cacheCreation: cacheCreationTokens,
            cacheRead: cacheReadTokens, output: outputTokens
        )
    }

    public static func displayModelName(_ rawModel: String) -> String {
        if let r = rate(for: rawModel) { return r.shortLabel }
        let cleaned = cleanModelKey(rawModel)
        return cleaned.isEmpty ? "unknown" : cleaned
    }
}
