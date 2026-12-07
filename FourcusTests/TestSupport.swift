import Foundation
@testable import Fourcus

enum TestClock {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    /** Builds a UTC date. 2026-11-30 is a Monday. */
    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return calendar.date(from: components)!
    }

    static let monday = date(2026, 11, 30, 8, 0)
}

enum Fixtures {
    static let companyID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
    static let projectAID = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!
    static let projectBID = UUID(uuidString: "20000000-0000-0000-0000-000000000002")!

    static func completeContext(next: String = "Send the draft") -> TaskContext {
        TaskContext(
            situation: "The client asked for a proposal.",
            whyItMatters: "It unblocks the contract.",
            doneWhen: "The client confirms receipt.",
            nextAction: next,
            openQuestions: [],
            sources: [SourceRef(provider: .slack, account: "acme", thread: "#sales", quote: "Can you send the proposal?", time: TestClock.monday)]
        )
    }

    static func card(source: String = "slack:acme:C1:1.0", organizationID: UUID = companyID, projectID: UUID? = projectAID, existing: UUID? = nil, blocker: String? = nil, kind: ReviewKind = .tagged) -> ReviewCard {
        ReviewCard(
            kind: kind,
            provider: .slack,
            sourceMessageID: source,
            organizationID: organizationID,
            projectID: projectID,
            summary: "The client wants a proposal.",
            context: completeContext(),
            blockingQuestion: blocker,
            existingTaskID: existing,
            suggestedTitle: "Send proposal",
            suggestedPriority: .p2,
            suggestedEstimateMinutes: 60,
            createdAt: TestClock.monday
        )
    }

    static func seededStore() throws -> WorkStore {
        let store = WorkStore(database: try AppDatabase())
        try store.save(Organization(id: companyID, name: "Acme", sortOrder: 1))
        try store.save(Project(id: projectAID, organizationID: companyID, name: "Portal", sortOrder: 0))
        try store.save(Project(id: projectBID, organizationID: companyID, name: "Billing", sortOrder: 1))
        return store
    }
}
