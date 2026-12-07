import Foundation

/** The hours of one weekday that count as available for work. */
struct DayHours: Codable, Hashable, Sendable {
    var weekday: Int
    var enabled: Bool
    var startMinute: Int
    var endMinute: Int
}

/** The weekly pattern of available working time. */
struct WorkingHours: Codable, Hashable, Sendable {
    var days: [DayHours]

    static let standard = WorkingHours(days: (1...7).map { weekday in
        let isWeekday = (2...6).contains(weekday)
        return DayHours(weekday: weekday, enabled: isWeekday, startMinute: 9 * 60, endMinute: 18 * 60)
    })

    /** The available block on the given day, if the day is enabled. */
    func block(on day: Date, calendar: Calendar) -> TimeBlock? {
        let weekday = calendar.component(.weekday, from: day)
        guard let hours = days.first(where: { $0.weekday == weekday }), hours.enabled, hours.endMinute > hours.startMinute else {
            return nil
        }
        guard
            let start = calendar.date(atMinuteOfDay: hours.startMinute, on: day),
            let end = calendar.date(atMinuteOfDay: hours.endMinute, on: day)
        else { return nil }
        return TimeBlock(start: start, end: end)
    }
}

/** Which scheduling strategy the planner uses. */
enum ScheduleMode: String, Codable, CaseIterable, Sendable {
    case deepWork
    case parallel

    var label: String {
        switch self {
        case .deepWork: return "Deep work"
        case .parallel: return "Parallel"
        }
    }
}

/** The model vendor used to review tagged messages. */
enum WatchModelProvider: String, Codable, CaseIterable, Sendable {
    case gemini
    case anthropic
    case openai

    var label: String {
        switch self {
        case .gemini: return "Gemini"
        case .anthropic: return "Claude Haiku"
        case .openai: return "OpenAI"
        }
    }

    var defaultModelID: String {
        switch self {
        case .gemini: return "gemini-3.5-flash-lite"
        case .anthropic: return "claude-haiku-5-5"
        case .openai: return "gpt-6-luna"
        }
    }
}

/** User preferences stored as one record. */
struct AppSettings: Codable, Hashable, Sendable {
    var workingHours: WorkingHours = .standard
    var deadlineWindowDays: Int = 2
    var defaultRecallHour: Int = 9
    var scheduleMode: ScheduleMode = .deepWork
    var horizonDays: Int = 7
    var watchProvider: WatchModelProvider = .gemini
    var watchModelID: String = WatchModelProvider.gemini.defaultModelID
    var pollSeconds: Int = 180
    var sessionDirectory: String = ""
    var snapshotDirectory: String = ""
    var agentDirectory: String = ""
    var nodePath: String = ""
    var claudePath: String = ""
    var calendarRefreshMinutes: Int = 15
    var listenersPaused: Bool = false
    var googleClientID: String = ""
    var microsoftClientID: String = ""
    var microsoftTenant: String = "common"
    var snapshotCommitsToGit: Bool = true

    init() {}

    /** Decodes tolerantly so settings written by older builds still load. */
    init(from decoder: Decoder) throws {
        let defaults = AppSettings()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workingHours = try container.decodeIfPresent(WorkingHours.self, forKey: .workingHours) ?? defaults.workingHours
        deadlineWindowDays = try container.decodeIfPresent(Int.self, forKey: .deadlineWindowDays) ?? defaults.deadlineWindowDays
        defaultRecallHour = try container.decodeIfPresent(Int.self, forKey: .defaultRecallHour) ?? defaults.defaultRecallHour
        scheduleMode = try container.decodeIfPresent(ScheduleMode.self, forKey: .scheduleMode) ?? defaults.scheduleMode
        horizonDays = try container.decodeIfPresent(Int.self, forKey: .horizonDays) ?? defaults.horizonDays
        watchProvider = try container.decodeIfPresent(WatchModelProvider.self, forKey: .watchProvider) ?? defaults.watchProvider
        watchModelID = try container.decodeIfPresent(String.self, forKey: .watchModelID) ?? defaults.watchModelID
        pollSeconds = try container.decodeIfPresent(Int.self, forKey: .pollSeconds) ?? defaults.pollSeconds
        sessionDirectory = try container.decodeIfPresent(String.self, forKey: .sessionDirectory) ?? defaults.sessionDirectory
        snapshotDirectory = try container.decodeIfPresent(String.self, forKey: .snapshotDirectory) ?? defaults.snapshotDirectory
        agentDirectory = try container.decodeIfPresent(String.self, forKey: .agentDirectory) ?? defaults.agentDirectory
        nodePath = try container.decodeIfPresent(String.self, forKey: .nodePath) ?? defaults.nodePath
        claudePath = try container.decodeIfPresent(String.self, forKey: .claudePath) ?? defaults.claudePath
        calendarRefreshMinutes = try container.decodeIfPresent(Int.self, forKey: .calendarRefreshMinutes) ?? defaults.calendarRefreshMinutes
        listenersPaused = try container.decodeIfPresent(Bool.self, forKey: .listenersPaused) ?? defaults.listenersPaused
        googleClientID = try container.decodeIfPresent(String.self, forKey: .googleClientID) ?? defaults.googleClientID
        microsoftClientID = try container.decodeIfPresent(String.self, forKey: .microsoftClientID) ?? defaults.microsoftClientID
        microsoftTenant = try container.decodeIfPresent(String.self, forKey: .microsoftTenant) ?? defaults.microsoftTenant
        snapshotCommitsToGit = try container.decodeIfPresent(Bool.self, forKey: .snapshotCommitsToGit) ?? defaults.snapshotCommitsToGit
    }
}
