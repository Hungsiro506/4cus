import Foundation

/** What a Slack user token needs, and a ready app manifest so the app can be created in one paste. */
enum SlackSetup {
    static let scopes = [
        "channels:history", "groups:history", "im:history", "mpim:history",
        "channels:read", "groups:read", "im:read", "mpim:read",
        "users:read",
    ]

    static let appsURL = URL(string: "https://api.slack.com/apps?new_app=1")!

    static let tokenPrefix = "xoxp-"

    /** The scopes as one comma-separated line. */
    static var scopeList: String { scopes.joined(separator: ",") }

    /** A Slack app manifest in JSON that requests exactly the user scopes above and nothing else. */
    static func manifestJSON(appName: String = "4cus") -> String {
        let manifest: [String: Any] = [
            "display_information": ["name": appName],
            "oauth_config": ["scopes": ["user": scopes]],
            "settings": [
                "org_deploy_enabled": false,
                "socket_mode_enabled": false,
                "token_rotation_enabled": false,
            ],
        ]
        guard
            let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]),
            let text = String(data: data, encoding: .utf8)
        else { return "" }
        return text
    }

    /** Explains why a pasted token cannot work, or returns nil when it looks right. */
    static func tokenProblem(_ token: String) -> String? {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return "Paste the User OAuth Token." }
        if value.hasPrefix("xoxb-") { return "This is a bot token. Use the User OAuth Token that starts with xoxp-." }
        if !value.hasPrefix(tokenPrefix) { return "A Slack user token starts with xoxp-." }
        return nil
    }
}
