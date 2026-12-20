import CoreGraphics
import Foundation
import os
import Security
#if canImport(UIKit)
import UIKit
#endif

private let aiBackendAppGroupIdentifier = "group.com.justin.yubi"
private let aiBackendLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Sasu",
    category: "AIBackend"
)

enum AIBackend: String, CaseIterable, Identifiable {
    // The default, so listed first. Keeps the raw value from when the app was named
    // Yubi, so existing saved selections still load.
    case sasuCloud = "yubiCloud"
    case openAI
    // Keeps its original raw value so existing saved selections still load.
    case claudeOpus = "claudeFable"

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .sasuCloud:
            return SasuCloud.displayName
        case .openAI:
            return "OpenAI"
        case .claudeOpus:
            return "Claude Opus 5.5"
        }
    }

    var detail: String {
        switch self {
        case .sasuCloud:
            return "private and free, with a daily limit"
        case .openAI:
            return "your own API key, lower cost"
        case .claudeOpus:
            return "your own API key, higher cost"
        }
    }

    /// The company that receives what is translated: the third party the user is asked
    /// about, in the app, before anything is sent.
    var sharingRecipient: String {
        switch self {
        case .sasuCloud:
            return "Tinfoil"
        case .openAI:
            return "OpenAI"
        case .claudeOpus:
            return "Anthropic"
        }
    }
}

/// How fast OpenAI answers, by its `service_tier`: Fast costs 2× standard and
/// Ultrafast 6×, for GPT-6.1 Sol.
enum OpenAISpeed: String, CaseIterable, Identifiable {
    case standard
    case fast
    case ultrafast

    var id: String { rawValue }

    /// "default" rather than leaving it out, which would follow the tier set on the
    /// user's OpenAI project: standard here always means standard price.
    var serviceTier: String {
        switch self {
        case .standard:
            return "default"
        case .fast:
            return "fast"
        case .ultrafast:
            return "ultrafast"
        }
    }
}

enum AIBackendSettings {
    private static let backendKey = "YubiAIBackend"
    private static let legacyOpenAIUltrafastKey = "YubiOpenAIUltrafast"
    private static let openAISpeedKey = "SasuOpenAISpeed"
    private static let claudeFastKey = "SasuClaudeFast"
    private static let legacyOpenAIAPIKeyKey = "YubiOpenAIAPIKey"
    private static let legacyClaudeAPIKeyKey = "YubiClaudeAPIKey"
    private static let allowedSharingKey = "SasuAllowedSharingBackends"
    private static let askedSharingKey = "SasuAskedSharingBackends"

    static var selectedBackend: AIBackend {
        get {
            // A saved choice that no longer exists (Apple Private Cloud Compute, removed
            // because it never worked in the keyboard) falls back to the default.
            guard let rawValue = userDefaults.string(forKey: backendKey),
                  let backend = AIBackend(rawValue: rawValue)
            else {
                return defaultBackend
            }

            return backend
        }
        set {
            userDefaults.set(newValue.rawValue, forKey: backendKey)
        }
    }

    /// With nothing chosen: Sasu Private Cloud, the free backend.
    private static var defaultBackend: AIBackend {
        // OpenAI used to be the default and wasn't saved until the user picked another
        // backend, so an OpenAI key with no saved choice means they're already using OpenAI.
        openAIAPIKey.isEmpty ? .sasuCloud : .openAI
    }

    /// Whether the user has allowed sending what they translate to this backend's
    /// provider. Asked in the app, once per backend; nothing is sent without it.
    static func isSharingAllowed(for backend: AIBackend) -> Bool {
        (userDefaults.stringArray(forKey: allowedSharingKey) ?? []).contains(backend.rawValue)
    }

    static func setSharingAllowed(_ isAllowed: Bool, for backend: AIBackend) {
        var backends = Set(userDefaults.stringArray(forKey: allowedSharingKey) ?? [])
        if isAllowed {
            backends.insert(backend.rawValue)
        } else {
            backends.remove(backend.rawValue)
        }
        userDefaults.set(backends.sorted(), forKey: allowedSharingKey)
    }

    /// Whether the user was already asked about this backend. Someone who said no isn't
    /// asked again each time Sasu opens; Setup keeps the choice within reach.
    static func hasAskedAboutSharing(for backend: AIBackend) -> Bool {
        (userDefaults.stringArray(forKey: askedSharingKey) ?? []).contains(backend.rawValue)
    }

    static func noteAskedAboutSharing(for backend: AIBackend) {
        var backends = Set(userDefaults.stringArray(forKey: askedSharingKey) ?? [])
        backends.insert(backend.rawValue)
        userDefaults.set(backends.sorted(), forKey: askedSharingKey)
    }

    /// The faster, costlier speeds are a choice: standard until the user picks one.
    /// Someone who had turned on Ultrafast before speeds were a choice keeps it.
    static var openAISpeed: OpenAISpeed {
        get {
            if let rawValue = userDefaults.string(forKey: openAISpeedKey),
               let speed = OpenAISpeed(rawValue: rawValue) {
                return speed
            }

            return userDefaults.bool(forKey: legacyOpenAIUltrafastKey) ? .ultrafast : .standard
        }
        set {
            userDefaults.set(newValue.rawValue, forKey: openAISpeedKey)
        }
    }

    /// Claude's fast mode: off until the user turns it on.
    static var claudeFastEnabled: Bool {
        get {
            userDefaults.bool(forKey: claudeFastKey)
        }
        set {
            userDefaults.set(newValue, forKey: claudeFastKey)
        }
    }

    static var openAIAPIKey: String {
        get {
            removeLegacyAPIKey(forKey: legacyOpenAIAPIKeyKey)
            return AIBackendCredentialStore.read(account: "openai")
        }
        set {
            removeLegacyAPIKey(forKey: legacyOpenAIAPIKeyKey)
            AIBackendCredentialStore.write(newValue, account: "openai")
        }
    }

    static var claudeAPIKey: String {
        get {
            removeLegacyAPIKey(forKey: legacyClaudeAPIKeyKey)
            return AIBackendCredentialStore.read(account: "claude")
        }
        set {
            removeLegacyAPIKey(forKey: legacyClaudeAPIKeyKey)
            AIBackendCredentialStore.write(newValue, account: "claude")
        }
    }

    private static var userDefaults: UserDefaults {
        UserDefaults(suiteName: aiBackendAppGroupIdentifier) ?? .standard
    }

    /// The defaults the app and the keyboard share.
    static var sharedDefaults: UserDefaults {
        userDefaults
    }

    private static func removeLegacyAPIKey(forKey key: String) {
        userDefaults.removeObject(forKey: key)
    }
}

enum AIBackendCredentialStore {
    private static let service = "com.justin.yubi.ai-backend"
    private static let accessGroupInfoKey = "SasuKeychainAccessGroup"

    static func read(account: String) -> String {
        guard var query = baseQuery(account: account) else {
            return ""
        }

        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return ""
        }

        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8)
        else {
            aiBackendLogger.error("Could not read \(account, privacy: .public) API key from Keychain; status=\(status, privacy: .public)")
            return ""
        }

        return value
    }

    static func write(_ value: String, account: String) {
        guard let query = baseQuery(account: account) else {
            return
        }

        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                aiBackendLogger.error("Could not remove \(account, privacy: .public) API key from Keychain; status=\(status, privacy: .public)")
            }
            return
        }

        let data = Data(trimmedValue.utf8)
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData: data] as CFDictionary
        )

        if updateStatus == errSecSuccess {
            return
        }

        guard updateStatus == errSecItemNotFound else {
            aiBackendLogger.error("Could not update \(account, privacy: .public) API key in Keychain; status=\(updateStatus, privacy: .public)")
            return
        }

        var attributes = query
        attributes[kSecValueData] = data
        attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus != errSecSuccess {
            aiBackendLogger.error("Could not save \(account, privacy: .public) API key in Keychain; status=\(addStatus, privacy: .public)")
        }
    }

    private static func baseQuery(account: String) -> [CFString: Any]? {
        guard let accessGroup = Bundle.main.object(forInfoDictionaryKey: accessGroupInfoKey) as? String,
              !accessGroup.isEmpty,
              !accessGroup.contains("$(")
        else {
            aiBackendLogger.error("Shared Keychain access group is missing from Info.plist")
            return nil
        }

        return [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessGroup: accessGroup
        ]
    }
}

enum AIBackendClient {
    private static let openAIModel = "gpt-6.1-sol"
    private static let claudeModel = "claude-opus-5-5"
    private static let claudeRefusalMessage = "Claude declined to analyze this content."
    typealias StatusHandler = @Sendable (String) -> Void
    typealias PartialResultHandler = @Sendable (String) async -> Void

    static func analyzeScreenshotText(
        _ text: String,
        targetLanguage: String,
        status: StatusHandler? = nil,
        partialResult: PartialResultHandler? = nil
    ) async throws -> String {
        let instructions = """
        You analyze OCR text extracted from an iPhone screenshot. Correct obvious OCR noise, summarize what is on screen, and translate the meaningful text into natural \(targetLanguage). Return only the requested sections.
        """
        let prompt = """
        OCR text:
        \(text)

        Return:
        Summary: one short sentence.
        Translation (Markdown, \(targetLanguage)): fluent translated text in Markdown. Preserve names, numbers, URLs, UI labels, and useful structure. Use Markdown lists, emphasis, or tables only when they make the translation clearer.
        """

        return try await respond(
            instructions: instructions,
            prompt: prompt,
            status: status,
            partialResult: partialResult
        )
    }

    static func analyzeScreenshotImage(
        _ cgImage: CGImage,
        targetLanguage: String,
        status: StatusHandler? = nil,
        partialResult: PartialResultHandler? = nil
    ) async throws -> String {
        let instructions = """
        You analyze iPhone screenshots from image input. Read visible text directly from the image. Infer the source language from the image. Summarize what is on screen and translate the meaningful visible text into natural \(targetLanguage). Return only the requested sections.
        """
        let prompt = """
        Analyze this screenshot.

        Return exactly:
        Summary: one short sentence.
        Translation (Markdown, \(targetLanguage)): fluent translated text in Markdown. Preserve names, numbers, URLs, UI labels, and useful structure. Use Markdown lists, emphasis, or tables only when they make the translation clearer.
        """

        try requireSharingAllowed()

        switch AIBackendSettings.selectedBackend {
        case .sasuCloud:
            status?("Preparing image for \(SasuCloud.displayName)...")
            let image = try uploadImage(from: cgImage)
            status?("\(SasuCloud.displayName) is analyzing the image...")
            return try await sasuCloudResponse(
                instructions: instructions,
                prompt: prompt,
                image: image,
                partialResult: partialResult
            )
        case .openAI:
            status?("Preparing image for OpenAI...")
            let image = try uploadImage(from: cgImage)
            status?("OpenAI is analyzing the image...")
            return try await openAIResponse(
                instructions: instructions,
                prompt: prompt,
                image: image,
                status: status,
                partialResult: partialResult
            )
        case .claudeOpus:
            status?("Preparing image for Claude Opus 5.5...")
            let image = try uploadImage(from: cgImage)
            status?("Claude Opus 5.5 is analyzing the image...")
            return try await claudeResponse(
                instructions: instructions,
                prompt: prompt,
                image: image,
                status: status,
                partialResult: partialResult
            )
        }
    }

    static func translate(
        _ text: String,
        targetLanguage: String,
        toneInstruction: String?,
        status: StatusHandler? = nil,
        partialResult: PartialResultHandler? = nil
    ) async throws -> String {
        let toneSentence = toneInstruction.map { " Use \($0)." } ?? ""
        let instructions = """
        Detect the source language and translate user-selected text into natural \(targetLanguage).\(toneSentence) Return only the translation, with no explanation, labels, or quotation marks.
        """
        let prompt = """
        Detect the source language and translate this text to \(targetLanguage).\(toneSentence) Preserve names, numbers, URLs, and line breaks where reasonable. Return only the translation:

        \(text)
        """

        return try await respond(
            instructions: instructions,
            prompt: prompt,
            status: status,
            partialResult: partialResult
        )
    }

    /// Nothing goes to a provider the user hasn't allowed. Every request, from the app,
    /// the Shortcut or the keyboard, passes through here first.
    private static func requireSharingAllowed() throws {
        let backend = AIBackendSettings.selectedBackend
        guard AIBackendSettings.isSharingAllowed(for: backend) else {
            throw AIBackendError.sharingNotAllowed(backend.sharingRecipient)
        }
    }

    private static func respond(
        instructions: String,
        prompt: String,
        status: StatusHandler? = nil,
        partialResult: PartialResultHandler? = nil
    ) async throws -> String {
        try requireSharingAllowed()

        switch AIBackendSettings.selectedBackend {
        case .sasuCloud:
            status?("\(SasuCloud.displayName) is analyzing the text...")
            return try await sasuCloudResponse(
                instructions: instructions,
                prompt: prompt,
                image: nil,
                partialResult: partialResult
            )
        case .openAI:
            status?("OpenAI is analyzing the text...")
            return try await openAIResponse(
                instructions: instructions,
                prompt: prompt,
                image: nil,
                status: status,
                partialResult: partialResult
            )
        case .claudeOpus:
            status?("Claude Opus 5.5 is analyzing the text...")
            return try await claudeResponse(
                instructions: instructions,
                prompt: prompt,
                image: nil,
                status: status,
                partialResult: partialResult
            )
        }
    }

    private static func sasuCloudResponse(
        instructions: String,
        prompt: String,
        image: UploadImage?,
        partialResult: PartialResultHandler?
    ) async throws -> String {
        let content: Any
        if let image {
            content = [
                ["type": "text", "text": prompt],
                ["type": "image_url", "image_url": ["url": image.dataURL]]
            ]
        } else {
            content = prompt
        }

        aiBackendLogger.info("Starting \(SasuCloud.displayName, privacy: .public) request")
        let output = try await SasuCloud.chat(
            instructions: instructions,
            content: content,
            partialResult: partialResult
        )
        aiBackendLogger.info("\(SasuCloud.displayName, privacy: .public) request completed; characters=\(output.count, privacy: .public)")
        return try nonEmptyCleanedOutput(output)
    }

    private static func openAIResponse(
        instructions: String,
        prompt: String,
        image: UploadImage?,
        status: StatusHandler?,
        partialResult: PartialResultHandler? = nil
    ) async throws -> String {
        let apiKey = AIBackendSettings.openAIAPIKey
        guard !apiKey.isEmpty else {
            throw AIBackendError.missingAPIKey("OpenAI")
        }

        let speed = AIBackendSettings.openAISpeed
        guard speed == .ultrafast else {
            return try await openAIResponse(apiKey: apiKey, instructions: instructions, prompt: prompt, image: image, serviceTier: speed.serviceTier, status: status, partialResult: partialResult)
        }

        // Ultrafast has its own capacity, so fall back to Fast when it runs out.
        do {
            return try await openAIResponse(apiKey: apiKey, instructions: instructions, prompt: prompt, image: image, serviceTier: speed.serviceTier, status: status, partialResult: partialResult)
        } catch AIBackendError.capacityUnavailable {
            aiBackendLogger.info("OpenAI Ultrafast unavailable; retrying with Fast")
            return try await openAIResponse(apiKey: apiKey, instructions: instructions, prompt: prompt, image: image, serviceTier: OpenAISpeed.fast.serviceTier, status: status, partialResult: partialResult)
        }
    }

    private static func openAIResponse(
        apiKey: String,
        instructions: String,
        prompt: String,
        image: UploadImage?,
        serviceTier: String,
        status: StatusHandler?,
        partialResult: PartialResultHandler?
    ) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var content: [[String: Any]] = [
            ["type": "input_text", "text": prompt]
        ]
        if let image {
            content.append([
                "type": "input_image",
                "image_url": image.dataURL
            ])
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": openAIModel,
            "service_tier": serviceTier,
            "stream": partialResult != nil,
            // OpenAI keeps responses unless told not to; Sasu never asks for one again.
            "store": false,
            "instructions": instructions,
            "reasoning": [
                "effort": "medium"
            ],
            "input": [
                [
                    "role": "user",
                    "content": content
                ]
            ]
        ])

        guard let partialResult else {
            let data = try await responseData(for: request, provider: "OpenAI", status: status)
            return try nonEmptyCleanedOutput(extractOpenAIText(from: data))
        }

        return try await streamedResponse(
            for: request,
            provider: "OpenAI",
            status: status,
            partialResult: partialResult
        ) { event in
            guard event["type"] as? String == "response.output_text.delta" else {
                return nil
            }
            return event["delta"] as? String
        }
    }

    private static func claudeResponse(
        instructions: String,
        prompt: String,
        image: UploadImage?,
        status: StatusHandler?,
        partialResult: PartialResultHandler? = nil
    ) async throws -> String {
        let apiKey = AIBackendSettings.claudeAPIKey
        guard !apiKey.isEmpty else {
            throw AIBackendError.missingAPIKey("Claude")
        }

        guard AIBackendSettings.claudeFastEnabled else {
            return try await claudeResponse(apiKey: apiKey, instructions: instructions, prompt: prompt, image: image, fast: false, status: status, partialResult: partialResult)
        }

        // Fast mode has its own capacity, so fall back to standard speed when it runs out.
        do {
            return try await claudeResponse(apiKey: apiKey, instructions: instructions, prompt: prompt, image: image, fast: true, status: status, partialResult: partialResult)
        } catch AIBackendError.capacityUnavailable {
            aiBackendLogger.info("Claude fast mode unavailable; retrying at standard speed")
            return try await claudeResponse(apiKey: apiKey, instructions: instructions, prompt: prompt, image: image, fast: false, status: status, partialResult: partialResult)
        }
    }

    private static func claudeResponse(
        apiKey: String,
        instructions: String,
        prompt: String,
        image: UploadImage?,
        fast: Bool,
        status: StatusHandler?,
        partialResult: PartialResultHandler?
    ) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var content: [[String: Any]] = []
        if let image {
            content.append([
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": image.mediaType,
                    "data": image.base64Data
                ]
            ])
        }
        content.append(["type": "text", "text": prompt])

        var body: [String: Any] = [
            "model": claudeModel,
            // Thinking counts against max_tokens.
            "max_tokens": 16000,
            "thinking": ["type": "adaptive"],
            "output_config": ["effort": "medium"],
            "fallbacks": "default",
            "stream": partialResult != nil,
            "system": instructions,
            "messages": [
                [
                    "role": "user",
                    "content": content
                ]
            ]
        ]
        if fast {
            body["speed"] = "fast"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        guard let partialResult else {
            let data = try await responseData(for: request, provider: "Claude Opus 5.5", status: status)
            return try nonEmptyCleanedOutput(extractClaudeText(from: data))
        }

        return try await streamedResponse(
            for: request,
            provider: "Claude Opus 5.5",
            status: status,
            partialResult: partialResult
        ) { event in
            switch event["type"] as? String {
            case "error":
                let error = event["error"] as? [String: Any]
                throw AIBackendError.requestFailed(error?["message"] as? String ?? "Claude stopped responding.")
            case "message_delta":
                let delta = event["delta"] as? [String: Any]
                if delta?["stop_reason"] as? String == "refusal" {
                    throw AIBackendError.requestFailed(claudeRefusalMessage)
                }
                return nil
            case "content_block_delta":
                guard let delta = event["delta"] as? [String: Any],
                      delta["type"] as? String == "text_delta"
                else {
                    return nil
                }
                return delta["text"] as? String
            default:
                return nil
            }
        }
    }

    private static func streamedResponse(
        for request: URLRequest,
        provider: String,
        status: StatusHandler?,
        partialResult: PartialResultHandler,
        extractDelta: ([String: Any]) throws -> String?
    ) async throws -> String {
        status?("Waiting for \(provider)...")
        aiBackendLogger.info("Starting streaming \(provider, privacy: .public) request")

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AIBackendError.invalidResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            var errorData = Data()
            for try await byte in bytes {
                errorData.append(byte)
            }
            throw failure(statusCode: httpResponse.statusCode, body: errorData)
        }

        var accumulatedOutput = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else {
                continue
            }

            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard !payload.isEmpty, payload != "[DONE]",
                  let data = payload.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let delta = try extractDelta(event),
                  !delta.isEmpty
            else {
                continue
            }

            accumulatedOutput += delta
            await partialResult(accumulatedOutput)
        }

        aiBackendLogger.info("Streaming \(provider, privacy: .public) request completed; characters=\(accumulatedOutput.count, privacy: .public)")
        return try nonEmptyCleanedOutput(accumulatedOutput)
    }

    private static func responseData(for request: URLRequest, provider: String, status: StatusHandler?) async throws -> Data {
        status?("Waiting for \(provider)...")
        aiBackendLogger.info("Starting \(provider, privacy: .public) request")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AIBackendError.invalidResponse
        }

        aiBackendLogger.info("\(provider, privacy: .public) request completed; status=\(httpResponse.statusCode, privacy: .public), bytes=\(data.count, privacy: .public)")

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw failure(statusCode: httpResponse.statusCode, body: data)
        }

        return data
    }

    private static func failure(statusCode: Int, body: Data) -> AIBackendError {
        let message = errorMessage(from: body) ?? "HTTP \(statusCode)"
        return statusCode == 429 || statusCode == 529 ? .capacityUnavailable(message) : .requestFailed(message)
    }

    private static func errorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(data: data, encoding: .utf8)
        }

        if let error = object["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }

        return String(data: data, encoding: .utf8)
    }

    private static func extractOpenAIText(from data: Data) throws -> String {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIBackendError.invalidResponse
        }

        if let text = object["output_text"] as? String {
            return text
        }

        if let output = object["output"] as? [[String: Any]] {
            let chunks = output.flatMap { item -> [String] in
                guard let content = item["content"] as? [[String: Any]] else {
                    return []
                }

                return content.compactMap { contentItem in
                    if let text = contentItem["text"] as? String {
                        return text
                    }

                    return contentItem["output_text"] as? String
                }
            }

            if !chunks.isEmpty {
                return chunks.joined(separator: "\n")
            }
        }

        throw AIBackendError.invalidResponse
    }

    private static func extractClaudeText(from data: Data) throws -> String {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = object["content"] as? [[String: Any]]
        else {
            throw AIBackendError.invalidResponse
        }

        if object["stop_reason"] as? String == "refusal" {
            throw AIBackendError.requestFailed(claudeRefusalMessage)
        }

        let chunks = content.compactMap { item in
            item["text"] as? String
        }

        guard !chunks.isEmpty else {
            throw AIBackendError.invalidResponse
        }

        return chunks.joined(separator: "\n")
    }

    private static func nonEmptyCleanedOutput(_ output: String) throws -> String {
        let cleaned = cleanedModelOutput(output)
        guard !cleaned.isEmpty else {
            throw AIBackendError.emptyResponse
        }

        return cleaned
    }

    private static func cleanedModelOutput(_ output: String) -> String {
        var cleaned = output.trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.hasPrefix("\""), cleaned.hasSuffix("\""), cleaned.count >= 2 {
            cleaned.removeFirst()
            cleaned.removeLast()
        }

        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func uploadImage(from cgImage: CGImage) throws -> UploadImage {
        #if canImport(UIKit)
        let sourceSize = CGSize(width: cgImage.width, height: cgImage.height)
        let longestEdge = max(sourceSize.width, sourceSize.height)
        let maxUploadEdge: CGFloat = 1800
        let scale = longestEdge > maxUploadEdge ? maxUploadEdge / longestEdge : 1
        let targetSize = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let image = UIImage(cgImage: cgImage)
        let renderedImage = UIGraphicsImageRenderer(size: targetSize, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        guard let data = renderedImage.jpegData(compressionQuality: 0.82) else {
            throw AIBackendError.invalidImage
        }

        return UploadImage(data: data, mediaType: "image/jpeg")
        #else
        throw AIBackendError.invalidImage
        #endif
    }
}

private struct UploadImage {
    let data: Data
    let mediaType: String

    var base64Data: String {
        data.base64EncodedString()
    }

    var dataURL: String {
        "data:\(mediaType);base64,\(base64Data)"
    }
}

enum AIBackendError: Error, LocalizedError {
    case emptyResponse
    case invalidImage
    case invalidResponse
    case missingAPIKey(String)
    case capacityUnavailable(String)
    case sasuCloudNotSetUp
    case sasuCloudLimitReached
    case sasuCloudUnavailable
    case sharingNotAllowed(String)
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyResponse:
            return "The AI backend returned an empty response."
        case .invalidImage:
            return "Sasu could not prepare the image for the selected backend."
        case .invalidResponse:
            return "The AI backend returned an unexpected response."
        case .missingAPIKey(let provider):
            return "\(provider) API key is missing."
        case .sasuCloudNotSetUp:
            return "\(SasuCloud.displayName) isn't turned on. Open Sasu and turn it on in Setup."
        case .sasuCloudLimitReached:
            return "You've reached today's \(SasuCloud.displayName) limit. Try again tomorrow or choose another backend."
        case .sasuCloudUnavailable:
            return "\(SasuCloud.displayName) couldn't be reached. Check your connection and try again."
        case .sharingNotAllowed(let recipient):
            return "Sasu doesn't have your permission to send what you translate to \(recipient). Open Sasu and allow it in Setup."
        case .capacityUnavailable(let message), .requestFailed(let message):
            return message
        }
    }
}
