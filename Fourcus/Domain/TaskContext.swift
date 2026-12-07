import Foundation

/** A pointer back to the message or thread a piece of work came from. */
struct SourceRef: Codable, Hashable, Sendable {
    var provider: SourceProvider
    var account: String
    var thread: String
    var quote: String
    var link: String?
    var time: Date

    init(provider: SourceProvider, account: String = "", thread: String = "", quote: String = "", link: String? = nil, time: Date = Date()) {
        self.provider = provider
        self.account = account
        self.thread = thread
        self.quote = quote
        self.link = link
        self.time = time
    }
}

/** The written background that travels with a task. */
struct TaskContext: Codable, Hashable, Sendable {
    var situation: String
    var whyItMatters: String
    var doneWhen: String
    var nextAction: String
    var openQuestions: [String]
    var sources: [SourceRef]

    static let empty = TaskContext(situation: "", whyItMatters: "", doneWhen: "", nextAction: "", openQuestions: [], sources: [])

    init(situation: String = "", whyItMatters: String = "", doneWhen: String = "", nextAction: String = "", openQuestions: [String] = [], sources: [SourceRef] = []) {
        self.situation = situation
        self.whyItMatters = whyItMatters
        self.doneWhen = doneWhen
        self.nextAction = nextAction
        self.openQuestions = openQuestions
        self.sources = sources
    }

    /** Names of required fields that are blank. */
    var missingRequiredFields: [String] {
        var missing: [String] = []
        if situation.isBlank { missing.append("situation") }
        if whyItMatters.isBlank { missing.append("whyItMatters") }
        if doneWhen.isBlank { missing.append("doneWhen") }
        if nextAction.isBlank { missing.append("nextAction") }
        return missing
    }

    var isComplete: Bool { missingRequiredFields.isEmpty }

    var isEmpty: Bool {
        situation.isBlank && whyItMatters.isBlank && doneWhen.isBlank && nextAction.isBlank && openQuestions.isEmpty && sources.isEmpty
    }

    /** Folds newer information into this context without discarding what is already written. */
    mutating func merge(_ incoming: TaskContext) {
        if situation.isBlank { situation = incoming.situation }
        if whyItMatters.isBlank { whyItMatters = incoming.whyItMatters }
        if doneWhen.isBlank { doneWhen = incoming.doneWhen }
        if !incoming.nextAction.isBlank { nextAction = incoming.nextAction }
        for question in incoming.openQuestions where !openQuestions.contains(question) {
            openQuestions.append(question)
        }
        for source in incoming.sources where !sources.contains(source) {
            sources.append(source)
        }
    }
}

extension String {
    /** True when the string holds only whitespace. */
    var isBlank: Bool {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /** The string with surrounding whitespace removed. */
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
