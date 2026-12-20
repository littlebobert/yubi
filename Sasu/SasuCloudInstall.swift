import CryptoKit
import DeviceCheck
import Foundation
import os

private let sasuCloudInstallLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Sasu",
    category: "SasuCloud"
)

/// This iPhone's pass for Sasu Private Cloud, for anyone without an invite. The app
/// only: App Attest doesn't run in the keyboard, which reads the token this saves.
///
/// Turning Sasu Private Cloud on has App Attest show Sasu's relay that this is a real
/// iPhone running Sasu. The relay answers with a token good for 90 days. Before it
/// runs out, the same App Attest key signs for a new one. The relay counts requests
/// per token, which is what lets Sasu Private Cloud be free.
enum SasuCloudInstall {
    enum Problem: Error, Equatable {
        /// App Attest isn't available here (the simulator, some older devices).
        case unsupported
        /// The relay isn't registering more iPhones for now.
        case full
        /// This install was cut off.
        case revoked
        /// The relay or Apple didn't accept what App Attest produced, with why.
        case refused(String)
        /// No answer from the relay or from Apple's attestation servers.
        case unreachable
    }

    /// A token is renewed once it has this long left. Long, since only opening the
    /// app renews it and someone who only uses the keyboard may not for weeks.
    private static let renewalWindow: TimeInterval = 45 * 24 * 3600
    /// After a failed renewal, how long before the next try.
    private static let retryPause: TimeInterval = 6 * 3600
    private static let lastAttemptKey = "YubiCloudLastRenewalAttempt"

    /// Whether this iPhone can get a token at all.
    static var isSupported: Bool {
        DCAppAttestService.shared.isSupported
    }

    // MARK: Registering and renewing

    /// A new App Attest key, attested, exchanged for a token. Takes a few seconds and
    /// needs the network; the person is waiting on the Setup screen when this runs.
    static func register() async -> Result<SasuCloud.Token, Problem> {
        let service = DCAppAttestService.shared
        guard service.isSupported else { return .failure(.unsupported) }

        let challenge: String
        switch await fetchChallenge() {
        case .success(let value): challenge = value
        case .failure(let problem): return .failure(problem)
        }

        let keyID: String
        let attestation: Data
        do {
            keyID = try await service.generateKey()
            attestation = try await service.attestKey(keyID, clientDataHash: hash(of: challenge))
        } catch {
            return .failure(problem(from: error))
        }

        let body = ["keyId": keyID, "attestation": attestation.base64EncodedString(), "challenge": challenge]
        let result = await exchange(path: "api/register", body: body, bearer: nil)
        if case .success(let token) = result {
            SasuCloud.attestKeyID = keyID
            SasuCloud.storedToken = token
            AIBackendSettings.sharedDefaults.removeObject(forKey: SasuCloud.needsRenewalKey)
            sasuCloudInstallLogger.notice("Registered this iPhone")
        }
        return result
    }

    /// The same key signing for a fresh token. A key that's gone (a restore to another
    /// iPhone, a reinstall) or a token the relay no longer knows registers afresh.
    static func renew() async -> Result<SasuCloud.Token, Problem> {
        let service = DCAppAttestService.shared
        guard service.isSupported else { return .failure(.unsupported) }

        let keyID = SasuCloud.attestKeyID
        guard let held = SasuCloud.storedToken, !keyID.isEmpty else {
            return await register()
        }

        let challenge: String
        switch await fetchChallenge() {
        case .success(let value): challenge = value
        case .failure(let problem): return .failure(problem)
        }

        let assertion: Data
        do {
            assertion = try await service.generateAssertion(keyID, clientDataHash: hash(of: challenge))
        } catch {
            // The key is gone or won't sign: start over with a new one.
            if case .refused = problem(from: error) {
                return await register()
            }
            return .failure(problem(from: error))
        }

        let body = ["challenge": challenge, "assertion": assertion.base64EncodedString()]
        let result = await exchange(path: "api/renew", body: body, bearer: held.token)
        switch result {
        case .success(let token):
            SasuCloud.storedToken = token
            AIBackendSettings.sharedDefaults.removeObject(forKey: SasuCloud.needsRenewalKey)
            sasuCloudInstallLogger.notice("Renewed this iPhone's token")
            return result
        case .failure(.refused(let why)) where why == "invalid" || why == "assertion-failed":
            // The relay's signing secret changed, or the key no longer matches.
            return await register()
        case .failure:
            return result
        }
    }

    /// Whether the token should be renewed now: this iPhone has one, no invite stands
    /// in for it, and it is nearly over, over, or was turned down.
    static func needsRenewal(now: Date = .now) -> Bool {
        let defaults = AIBackendSettings.sharedDefaults
        guard SasuCloud.inviteCode.isEmpty, let token = SasuCloud.storedToken else { return false }
        if let last = defaults.object(forKey: lastAttemptKey) as? Date, now.timeIntervalSince(last) < retryPause, now >= last {
            return false
        }
        return defaults.bool(forKey: SasuCloud.needsRenewalKey) || token.expires.timeIntervalSince(now) < renewalWindow
    }

    /// Renews when `needsRenewal`. Run when Sasu opens.
    static func renewIfNeeded(now: Date = .now) async {
        guard needsRenewal(now: now) else { return }
        let defaults = AIBackendSettings.sharedDefaults
        defaults.set(now, forKey: lastAttemptKey)

        switch await renew() {
        case .success:
            defaults.removeObject(forKey: lastAttemptKey)
        case .failure(.revoked):
            SasuCloud.removeToken()
            sasuCloudInstallLogger.notice("This iPhone's token was revoked")
        case .failure(let problem):
            sasuCloudInstallLogger.error("Token not renewed: \(String(describing: problem), privacy: .public)")
        }
    }

    // MARK: Invites

    /// The app's link schemes: `sasu`, and `yubi` from when the app had that name.
    static let urlSchemes: Set<String> = ["sasu", "yubi"]

    /// The code in a `sasu://cloud-invite?code=…` link.
    static func inviteCode(in url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), urlSchemes.contains(scheme),
              components.host?.lowercased() == "cloud-invite",
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty
        else {
            return nil
        }
        return code
    }

    enum InviteCheck: Equatable {
        case valid
        case invalid
        case unreachable
    }

    /// Whether an invite works, before it's saved.
    static func check(invite: String) async -> InviteCheck {
        var request = URLRequest(url: SasuCloud.baseURL.appending(path: "api/invite"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer \(invite)", forHTTPHeaderField: "Authorization")
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return .unreachable }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return .valid
        case 401, 403: return .invalid
        default: return .unreachable
        }
    }

    // MARK: The relay

    private static func hash(of challenge: String) -> Data {
        Data(SHA256.hash(data: Data(challenge.utf8)))
    }

    private static func send(_ request: URLRequest) async -> (Data, Int)? {
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func fetchChallenge() async -> Result<String, Problem> {
        var request = URLRequest(url: SasuCloud.baseURL.appending(path: "api/challenge"), timeoutInterval: 15)
        request.httpMethod = "POST"
        struct Reply: Decodable { let challenge: String }
        guard let (data, status) = await send(request), status == 200,
              let reply = try? JSONDecoder().decode(Reply.self, from: data)
        else {
            return .failure(.unreachable)
        }
        return .success(reply.challenge)
    }

    private static func exchange(path: String, body: [String: String], bearer: String?) async -> Result<SasuCloud.Token, Problem> {
        var request = URLRequest(url: SasuCloud.baseURL.appending(path: path), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONEncoder().encode(body)
        guard let (data, status) = await send(request) else { return .failure(.unreachable) }
        return tokenResult(from: data, status: status)
    }

    /// Reads the relay's `{ token, expires, dailyLimit }`, or its `{ error }`.
    private static func tokenResult(from data: Data, status: Int) -> Result<SasuCloud.Token, Problem> {
        struct Reply: Decodable {
            let token: String?
            let expires: Double?
            let dailyLimit: Int?
            let error: String?
        }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        switch status {
        case 200:
            guard let token = reply?.token, let expires = reply?.expires else { return .failure(.unreachable) }
            return .success(SasuCloud.Token(token: token, expires: Date(timeIntervalSince1970: expires), dailyLimit: reply?.dailyLimit))
        case 401: return .failure(.refused(reply?.error ?? "refused"))
        case 403: return .failure(reply?.error == "full" ? .full : .revoked)
        default: return .failure(.unreachable)
        }
    }

    /// App Attest's own errors: no connection to Apple is worth another try, anything
    /// else means this key or this device won't do.
    private static func problem(from error: any Error) -> Problem {
        guard let error = error as? DCError else { return .unreachable }
        switch error.code {
        case .serverUnavailable: return .unreachable
        case .featureUnsupported: return .unsupported
        default: return .refused("App Attest error \(error.code.rawValue)")
        }
    }
}
