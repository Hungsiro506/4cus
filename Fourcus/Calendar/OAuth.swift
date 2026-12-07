import CryptoKit
import Foundation
import Security

/** A PKCE verifier and its S256 challenge. */
struct PKCE: Equatable, Sendable {
    var verifier: String
    var challenge: String

    /** The challenge for a verifier, as base64url of its SHA-256. */
    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /** A fresh random verifier with its challenge. */
    static func make() -> PKCE {
        let verifier = base64URL(randomBytes(32))
        return PKCE(verifier: verifier, challenge: challenge(for: verifier))
    }

    /** A random opaque state value. */
    static func randomState() -> String {
        base64URL(randomBytes(16))
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/** Endpoints, scopes, and client details for one provider. */
struct OAuthProviderConfig: Equatable, Sendable {
    var vendor: CalendarVendor
    var clientID: String
    var clientSecret: String?
    var authorizeURL: URL
    var tokenURL: URL
    var scopes: [String]
    var extraParameters: [String: String]
    var redirectHost: String

    static let microsoftTeamsScopes = ["Chat.Read", "ChannelMessage.Read.All", "Team.ReadBasic.All", "Channel.ReadBasic.All"]

    /** Google, with read-only calendar access. */
    static func google(clientID: String, clientSecret: String?) throws -> OAuthProviderConfig {
        guard !clientID.isBlank else { throw CalendarError.notConfigured("Google") }
        return OAuthProviderConfig(
            vendor: .google,
            clientID: clientID.trimmed,
            clientSecret: clientSecret?.isBlank == false ? clientSecret?.trimmed : nil,
            authorizeURL: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenURL: URL(string: "https://oauth2.googleapis.com/token")!,
            scopes: ["openid", "email", "https://www.googleapis.com/auth/calendar.readonly"],
            extraParameters: ["access_type": "offline", "prompt": "consent"],
            redirectHost: "127.0.0.1"
        )
    }

    /** Microsoft identity platform, with read-only calendar access and optionally Teams chat reading. */
    static func microsoft(clientID: String, tenant: String, includeTeams: Bool) throws -> OAuthProviderConfig {
        guard !clientID.isBlank else { throw CalendarError.notConfigured("Microsoft") }
        let tenantName = tenant.isBlank ? "common" : tenant.trimmed
        var scopes = ["openid", "email", "profile", "offline_access", "Calendars.Read"]
        if includeTeams {
            scopes += microsoftTeamsScopes
        }
        return OAuthProviderConfig(
            vendor: .microsoft,
            clientID: clientID.trimmed,
            clientSecret: nil,
            authorizeURL: URL(string: "https://login.microsoftonline.com/\(tenantName)/oauth2/v2.0/authorize")!,
            tokenURL: URL(string: "https://login.microsoftonline.com/\(tenantName)/oauth2/v2.0/token")!,
            scopes: scopes,
            extraParameters: ["prompt": "select_account", "response_mode": "query"],
            redirectHost: "localhost"
        )
    }

    /** The browser URL that starts sign-in. */
    func authorizationURL(redirect: String, challenge: String, state: String) -> URL {
        var items = [
            ("client_id", clientID),
            ("redirect_uri", redirect),
            ("response_type", "code"),
            ("scope", scopes.joined(separator: " ")),
            ("state", state),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256")
        ]
        items += extraParameters.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        let query = items.map { "\(FormEncoding.encode($0.0))=\(FormEncoding.encode($0.1))" }.joined(separator: "&")
        return URL(string: authorizeURL.absoluteString + "?" + query)!
    }
}

/** Tokens returned by a provider. */
struct TokenSet: Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var idToken: String?

    /** True when the access token is still good for at least the margin. */
    func isFresh(at now: Date, margin: TimeInterval = 60) -> Bool {
        expiresAt.timeIntervalSince(now) > margin
    }
}

enum OAuthTokens {
    /** Reads a token endpoint response. */
    static func parse(_ data: Data, now: Date) throws -> TokenSet {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CalendarError.malformed("token response is not JSON")
        }
        if let error = root["error"] as? String {
            let detail = (root["error_description"] as? String) ?? error
            if error == "invalid_grant" {
                throw CalendarError.reauthorizationNeeded(detail)
            }
            throw CalendarError.remote(detail)
        }
        guard let access = root["access_token"] as? String else {
            throw CalendarError.malformed("token response has no access token")
        }
        let lifetime = (root["expires_in"] as? Double) ?? Double(root["expires_in"] as? Int ?? 3600)
        return TokenSet(
            accessToken: access,
            refreshToken: root["refresh_token"] as? String,
            expiresAt: now.addingTimeInterval(lifetime),
            idToken: root["id_token"] as? String
        )
    }
}

enum JWT {
    /** The payload claims of a token. The signature is not checked; the token came straight from the provider over TLS. */
    static func claims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 {
            payload += "="
        }
        guard let data = Data(base64Encoded: payload) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /** The account email from an id token. */
    static func email(from idToken: String?) -> String? {
        guard let idToken, let claims = claims(idToken) else { return nil }
        return (claims["email"] as? String) ?? (claims["preferred_username"] as? String)
    }
}

/** Exchanges and refreshes OAuth tokens. */
struct OAuthClient: Sendable {
    var transport: HTTPTransport

    /** Trades an authorization code for tokens. */
    func exchange(code: String, verifier: String, redirect: String, config: OAuthProviderConfig, now: Date) async throws -> TokenSet {
        var pairs = [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirect),
            ("client_id", config.clientID),
            ("code_verifier", verifier)
        ]
        if let secret = config.clientSecret {
            pairs.append(("client_secret", secret))
        }
        return try await post(pairs, to: config.tokenURL, now: now)
    }

    /** Gets a new access token from a refresh token. A rotated refresh token is returned when the provider sends one. */
    func refresh(refreshToken: String, config: OAuthProviderConfig, now: Date) async throws -> TokenSet {
        var pairs = [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", config.clientID)
        ]
        if let secret = config.clientSecret {
            pairs.append(("client_secret", secret))
        }
        return try await post(pairs, to: config.tokenURL, now: now)
    }

    private func post(_ pairs: [(String, String)], to url: URL, now: Date) async throws -> TokenSet {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormEncoding.body(pairs)
        let (data, _) = try await transport.send(request)
        return try OAuthTokens.parse(data, now: now)
    }
}
