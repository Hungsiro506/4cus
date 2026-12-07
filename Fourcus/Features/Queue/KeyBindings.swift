import Foundation

/** What a single key press asks the app to do. */
enum KeyAction: Equatable {
    case moveDown
    case moveUp
    case setPriority(Priority)
    case editEstimate
    case editDeadline
    case schedule
    case park
    case done
    case addFocusInterval
    case accept
    case dismiss
    case openContext
    case startSession
    case start
    case go(Screen)
    case openPalette
    case capture
    case toggleAttention
    case pin
    case previousPeriod
    case nextPeriod
    case jumpToNow
    case toggleMark
    case moveToProject
    case showShortcuts
}

/** Turns characters into actions, including the two-key "g" prefix. */
struct KeyResolver {
    static let prefixTimeout: TimeInterval = 1.5

    private var pendingPrefixAt: Date?

    /** Resolves one typed character. Returns nil when the key is a prefix or is not bound. */
    mutating func resolve(_ character: String, at time: Date) -> KeyAction? {
        if let started = pendingPrefixAt {
            pendingPrefixAt = nil
            if time.timeIntervalSince(started) <= Self.prefixTimeout {
                switch character {
                case "t": return .go(.today)
                case "q": return .go(.remaining)
                case "i": return .go(.inbox)
                case "r": return .go(.review)
                case "n": return .go(.integrations)
                case "w": return .go(.week)
                case "d": return .go(.day)
                default: return nil
                }
            }
        }

        switch character {
        case "g":
            pendingPrefixAt = time
            return nil
        case "j": return .moveDown
        case "k": return .moveUp
        case "1": return .setPriority(.p1)
        case "2": return .setPriority(.p2)
        case "3": return .setPriority(.p3)
        case "4": return .setPriority(.p4)
        case "e": return .editEstimate
        case "d": return .editDeadline
        case "s": return .schedule
        case "r": return .park
        case "x": return .done
        case "f": return .addFocusInterval
        case "a": return .accept
        case "u": return .dismiss
        case "c": return .openContext
        case "i": return .startSession
        case "b": return .start
        case "m": return .toggleAttention
        case "n": return .capture
        case "p": return .pin
        case "h": return .previousPeriod
        case "l": return .nextPeriod
        case "t": return .jumpToNow
        case " ": return .toggleMark
        case "o": return .moveToProject
        case "?": return .showShortcuts
        case "/": return .openPalette
        default: return nil
        }
    }
}
