import Foundation

/** Runs the browser sign-in: opens the consent page, waits for the loopback redirect, and exchanges the code. */
enum OAuthFlow {
    /** Signs the user in and returns the tokens. The caller supplies how to open the browser. */
    static func authorize(
        config: OAuthProviderConfig,
        client: OAuthClient,
        openURL: @Sendable (URL) -> Void,
        now: @Sendable () -> Date,
        timeout: Duration = .seconds(300)
    ) async throws -> TokenSet {
        let receiver = try LoopbackReceiver()
        defer { receiver.stop() }

        let port = try await receiver.start()
        let redirect = "http://\(config.redirectHost):\(port)"
        let pkce = PKCE.make()
        let state = PKCE.randomState()
        openURL(config.authorizationURL(redirect: redirect, challenge: pkce.challenge, state: state))

        let parameters = try await receiver.waitForCallback(timeout: timeout)
        if let error = parameters["error"] {
            throw CalendarError.authorizationDenied(parameters["error_description"] ?? error)
        }
        guard parameters["state"] == state else { throw CalendarError.stateMismatch }
        guard let code = parameters["code"] else { throw CalendarError.authorizationDenied("no code returned") }
        return try await client.exchange(code: code, verifier: pkce.verifier, redirect: redirect, config: config, now: now())
    }
}
