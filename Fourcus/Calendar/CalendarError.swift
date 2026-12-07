import Foundation

/** Failures while connecting to or reading from a calendar provider. */
enum CalendarError: LocalizedError, Equatable {
    case notConfigured(String)
    case authorizationDenied(String)
    case stateMismatch
    case timeout
    case http(Int, String)
    case malformed(String)
    case remote(String)
    case reauthorizationNeeded(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured(let name): return "\(name) is not configured. Add its client ID in Settings"
        case .authorizationDenied(let reason): return "Sign-in was not completed: \(reason)"
        case .stateMismatch: return "Sign-in response did not match the request"
        case .timeout: return "Sign-in timed out"
        case .http(let status, let body): return "Request failed with status \(status). \(body)"
        case .malformed(let what): return "Unexpected response: \(what)"
        case .remote(let message): return message
        case .reauthorizationNeeded(let account): return "Sign in again to \(account)"
        }
    }
}
