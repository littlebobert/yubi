import Foundation
import os
import Tinfoil

private let yubiCloudLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Yubi",
    category: "YubiCloud"
)

/// Yubi Private Cloud: the free backend, for the app and the keyboard.
///
/// A request is sealed on this iPhone to a chat model inside an enclave Tinfoil runs,
/// which Yubi verifies first. Yubi's relay (yubi-backend) passes it along unread: it
/// adds the Tinfoil API key and counts the request against a daily limit.
///
/// The relay takes a token, which the app gets through App Attest
/// (`YubiCloudInstall`), or an invite code. App Attest doesn't run in a keyboard
/// extension, so the keyboard only reads what the app saved in the shared Keychain.
enum YubiCloud {
    static let displayName = "Yubi Private Cloud"

    /// Where yubi-backend is deployed. A placeholder that resolves nowhere until it
    /// is: set this to the deployment's own URL, never to a guessed hostname that
    /// someone else could claim.
    private static let productionBaseURL = URL(string: "https://yubi-backend.invalid")!

    /// DeepSeek V4.1 Flash with no reasoning: the chat model Karui already uses on
    /// Tinfoil. It reads images, so screenshots go to it as they are.
    static let model = "deepseek-v4-1-flash"
    private static let reasoningEffort = "none"

    /// Room for a long translation or a screenshot's summary and translation.
    static let maxTokens = 4096

    private static let limitedUntilKey = "YubiCloudLimitedUntil"
    static let needsRenewalKey = "YubiCloudTokenNeedsRenewal"
    #if DEBUG
    static let debugBaseURLKey = "YubiCloudDebugBaseURL"
    #endif

    static var baseURL: URL {
        #if DEBUG
        // A relay run on this Mac (`npm run dev` in yubi-backend), set with
        // yubi://cloud-dev?base=http://localhost:8787 and cleared with yubi://cloud-dev.
        if let override = AIBackendSettings.sharedDefaults.string(forKey: debugBaseURLKey),
           let url = URL(string: override) {
            return url
        }
        #endif
        return productionBaseURL
    }

    // MARK: Credential

    /// What `/api/register` and `/api/renew` answer with.
    struct Token: Codable, Equatable, Sendable {
        let token: String
        let expires: Date
        /// Requests a day for this iPhone, as the relay said.
        var dailyLimit: Int?
    }

    private static let tokenAccount = "yubi-cloud-token"
    private static let attestKeyAccount = "yubi-cloud-attest-key"
    private static let inviteAccount = "yubi-cloud-invite"

    /// The token as saved, even one that has run out: a renewal still sends it.
    static var storedToken: Token? {
        get {
            let json = AIBackendCredentialStore.read(account: tokenAccount)
            guard !json.isEmpty else { return nil }
            return try? JSONDecoder().decode(Token.self, from: Data(json.utf8))
        }
        set {
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
                AIBackendCredentialStore.write("", account: tokenAccount)
                return
            }
            AIBackendCredentialStore.write(String(decoding: data, as: UTF8.self), account: tokenAccount)
        }
    }

    /// The token while it lasts.
    static func token(now: Date = .now) -> Token? {
        guard let token = storedToken, token.expires > now else { return nil }
        return token
    }

    /// The ID of this iPhone's App Attest key, which signs for a new token.
    static var attestKeyID: String {
        get { AIBackendCredentialStore.read(account: attestKeyAccount) }
        set { AIBackendCredentialStore.write(newValue, account: attestKeyAccount) }
    }

    /// An invite code: for testers, and for the simulator, which has no App Attest.
    static var inviteCode: String {
        get { AIBackendCredentialStore.read(account: inviteAccount) }
        set { AIBackendCredentialStore.write(newValue, account: inviteAccount) }
    }

    /// What goes with a request: an invite, which has no daily limit, or else this
    /// iPhone's token while it lasts.
    static func credential(now: Date = .now) -> String? {
        let invite = inviteCode
        return invite.isEmpty ? token(now: now)?.token : invite
    }

    /// Whether there is something to show the relay.
    static var isSetUp: Bool {
        credential() != nil
    }

    static func removeToken() {
        storedToken = nil
        attestKeyID = ""
    }

    // MARK: The daily limit

    /// Until when Yubi Private Cloud isn't asked, because the relay said today's
    /// requests are used up; nil when it can be asked.
    static func limitedUntil(now: Date = .now) -> Date? {
        let seconds = AIBackendSettings.sharedDefaults.double(forKey: limitedUntilKey)
        guard seconds > now.timeIntervalSince1970 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private static func noteLimited(until: Date?, now: Date = .now) {
        // With no time given, an hour: long enough not to keep asking in vain.
        let until = until ?? now.addingTimeInterval(3600)
        AIBackendSettings.sharedDefaults.set(until.timeIntervalSince1970, forKey: limitedUntilKey)
    }

    // MARK: Asking

    /// Starts verifying the enclave, if a request could follow, without waiting for
    /// it. Verifying takes a second or so once per launch, so it's started early.
    static func warmIfSelected() {
        guard AIBackendSettings.selectedBackend == .yubiCloud, isSetUp else { return }
        YubiCloudClient.shared.warm()
    }

    /// One chat completion. `content` is the user message's content: a string, or
    /// the parts of a message with an image. With `partialResult`, the answer is
    /// streamed and passed on as it grows.
    static func chat(
        instructions: String,
        content: Any,
        partialResult: (@Sendable (String) async -> Void)? = nil
    ) async throws -> String {
        guard let credential = credential() else {
            throw AIBackendError.yubiCloudNotSetUp
        }
        if limitedUntil() != nil {
            throw AIBackendError.yubiCloudLimitReached
        }

        let router: RouterHTTPClient
        do {
            router = try await YubiCloudClient.shared.router()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            yubiCloudLogger.error("Could not verify the enclave: \(String(describing: error), privacy: .public)")
            throw AIBackendError.yubiCloudUnavailable
        }

        // Built on the router's own base URL: a path with a leading slash would drop
        // the proxy's path.
        var request = URLRequest(url: router.baseURL.appendingPathComponent("v1/chat/completions"), timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "messages": [
                ["role": "system", "content": instructions],
                ["role": "user", "content": content]
            ],
            "temperature": 0,
            "reasoning_effort": reasoningEffort,
            "max_tokens": maxTokens,
            "stream": partialResult != nil
        ] as [String: Any])

        do {
            if let partialResult {
                return try await streamed(request, router: router, partialResult: partialResult)
            }

            let (data, response) = try await router.data(for: request)
            try check(response, body: data)
            return try text(fromCompletion: data)
        } catch let error as AIBackendError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            yubiCloudLogger.error("Request failed: \(String(describing: error), privacy: .public)")
            // Whatever went wrong, the next request verifies afresh rather than
            // trusting a connection that just failed.
            await YubiCloudClient.shared.drop(router)
            throw AIBackendError.yubiCloudUnavailable
        }
    }

    private static func streamed(
        _ request: URLRequest,
        router: RouterHTTPClient,
        partialResult: @Sendable (String) async -> Void
    ) async throws -> String {
        let opened = try await router.recoverableBytes(for: request)

        guard (200..<300).contains(opened.response.statusCode) else {
            var body = Data()
            for try await chunk in opened.body {
                body.append(chunk)
            }
            try check(opened.response, body: body)
            throw AIBackendError.invalidResponse
        }

        var output = ""
        var pending = Data()
        for try await chunk in opened.body {
            try Task.checkCancellation()
            pending.append(chunk)

            // Server-sent events, a line at a time; a chunk can end mid-line.
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...newline)

                guard let delta = try delta(fromEventLine: line), !delta.isEmpty else {
                    continue
                }

                output += delta
                await partialResult(output)
            }
        }

        // A last line with no newline after it.
        if let delta = try delta(fromEventLine: String(decoding: pending, as: UTF8.self)), !delta.isEmpty {
            output += delta
            await partialResult(output)
        }

        return output
    }

    /// The text one `data:` line of a streamed completion adds, if any.
    private static func delta(fromEventLine line: String) throws -> String? {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("data:") else { return nil }

        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]",
              let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]
        else {
            return nil
        }

        if let error = event["error"] as? [String: Any] {
            throw AIBackendError.requestFailed(error["message"] as? String ?? "\(displayName) stopped responding.")
        }

        let choice = (event["choices"] as? [[String: Any]])?.first
        let delta = choice?["delta"] as? [String: Any]
        return delta?["content"] as? String
    }

    private static func text(fromCompletion data: Data) throws -> String {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (object["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any]
        else {
            throw AIBackendError.invalidResponse
        }

        if let refusal = message["refusal"] as? String, !refusal.isEmpty {
            throw AIBackendError.requestFailed(refusal)
        }

        guard let content = message["content"] as? String else {
            throw AIBackendError.invalidResponse
        }

        return content
    }

    /// Throws for anything but success. The relay's own refusals carry `Yubi-Error`
    /// (and `Yubi-Resets`); anything else is Tinfoil's reply, passed through.
    private static func check(_ response: HTTPURLResponse, body: Data) throws {
        let status = response.statusCode
        guard !(200..<300).contains(status) else { return }

        let relayError = response.value(forHTTPHeaderField: "Yubi-Error")
        yubiCloudLogger.error("Request refused; status=\(status, privacy: .public), relayError=\(relayError ?? "-", privacy: .public)")

        switch relayError {
        case "daily-limit", "busy-today":
            noteLimited(until: response.value(forHTTPHeaderField: "Yubi-Resets").flatMap(date(fromISO:)))
            throw AIBackendError.yubiCloudLimitReached
        case "revoked":
            if inviteCode.isEmpty {
                removeToken()
            } else {
                inviteCode = ""
            }
            throw AIBackendError.yubiCloudNotSetUp
        case "invalid", "expired":
            if inviteCode.isEmpty {
                // The app signs for a new token the next time it opens.
                AIBackendSettings.sharedDefaults.set(true, forKey: needsRenewalKey)
            } else {
                // An invite the relay doesn't know won't start working; without it,
                // this iPhone's own token is used.
                inviteCode = ""
            }
            throw AIBackendError.yubiCloudNotSetUp
        case "too-long":
            throw AIBackendError.requestFailed("That's too much for \(displayName) to take at once.")
        case .some:
            throw AIBackendError.yubiCloudUnavailable
        case nil:
            throw AIBackendError.requestFailed(errorMessage(from: body) ?? "HTTP \(status)")
        }
    }

    private static func errorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let error = object["error"] as? [String: Any] {
            return error["message"] as? String
        }

        return object["error"] as? String
    }

    /// A time as JavaScript writes it, with or without fractions of a second.
    private static func date(fromISO text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

/// The enclave, verified. A verification lasts as long as the process: the first
/// request after launch waits for it, so `warm()` starts it early. It is never saved.
actor YubiCloudClient {
    static let shared = YubiCloudClient()

    /// The one verification in flight or done, and the relay it went through; nil
    /// until asked for, or after a failure.
    private var connecting: (base: URL, task: Task<RouterHTTPClient, any Error>)?

    nonisolated func warm() {
        Task { _ = try? await self.router() }
    }

    func router() async throws -> RouterHTTPClient {
        let base = YubiCloud.baseURL.appendingPathComponent("api/tinfoil")
        if let connecting, connecting.base == base {
            return try await connecting.task.value
        }

        let task = Task {
            try await RouterHTTPClient(options: RouterOptions(
                transport: .ehbp(proxyURL: base.appendingPathComponent("proxy")),
                fetchAttestation: .relay(base),
                fetchRouterAttestation: .relay(base)
            ))
        }
        connecting = (base, task)

        do {
            return try await task.value
        } catch {
            if connecting?.task == task {
                connecting = nil
            }
            throw error
        }
    }

    func drop(_ router: RouterHTTPClient) async {
        connecting = nil
        await router.close()
    }
}
