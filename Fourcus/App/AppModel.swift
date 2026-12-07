import AppKit
import Foundation
import GRDB
import Observation

/** A one-field prompt for editing a task's estimate or deadline. */
struct FieldPrompt: Identifiable, Equatable {
    enum Kind: Equatable {
        case estimate
        case deadline
    }

    var id = UUID()
    var kind: Kind
    var taskID: UUID
}

/** Which name the create sheet asks for. A project also needs the organization it goes into. */
enum CreationPrompt: Identifiable, Equatable {
    case organization
    case project(organizationID: UUID?)

    var id: String {
        switch self {
        case .organization: return "organization"
        case .project: return "project"
        }
    }
}

/** One notification from the helper, queued so it is applied in the order it arrived. */
struct HelperNotification: Sendable {
    var method: String
    var params: Data
}

/** The central state of the app: the loaded workspace, navigation, selection, and every user action. */
@MainActor
@Observable
final class AppModel {
    let store: WorkStore
    let secrets: SecretStore
    var calendar = Calendar.current

    private(set) var workspace = Workspace() {
        didSet {
            reconcileSelection(previous: oldValue)
            reactToWatchChanges(from: oldValue)
        }
    }
    var now = Date()
    var screen: Screen = .today {
        didSet {
            if screen != oldValue { selectedRowID = rows.first?.id }
        }
    }
    var selectedRowID: String?
    var timelineAnchor = Date() {
        didSet {
            if screen.isTimeline, selectedRow == nil { selectedRowID = rows.first?.id }
        }
    }
    var placement: PlacementDraft?
    var proposal: ScheduleProposal?
    var focusEditorOpen = false
    var restoreConfirmOpen = false
    var paletteOpen = false
    var captureOpen = false
    var parkTaskID: UUID?
    var fieldPrompt: FieldPrompt?
    var editingTaskID: UUID?
    var sessionTaskID: UUID?
    var pasteOpen = false
    var moveSheetOpen = false
    var shortcutsOpen = false
    var creationPrompt: CreationPrompt?
    var markedTaskIDs: Set<UUID> = []
    var scope: WorkScope = .all {
        didSet {
            if scope != oldValue {
                markedTaskIDs = []
                selectedRowID = rows.first?.id
            }
        }
    }
    var connectorStatuses: [ConnectorStatus] = []
    var settingsTab: SettingsTab = .organizations
    var integrationEnvironment = IntegrationEnvironment()
    var runningSessions: Set<UUID> = []
    var sessionActivity: [UUID: String] = [:]
    var deleteTaskID: UUID?
    var notice: String?
    var startupError: String?
    var openMainWindow: (() -> Void)?

    @ObservationIgnored private var keyResolver = KeyResolver()
    @ObservationIgnored private var cancellable: AnyDatabaseCancellable?
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored var watchersActive = false
    @ObservationIgnored var watchChangeCount = 0
    @ObservationIgnored var nextStepsInFlight = false
    @ObservationIgnored var nextStepsAttempt: Date?
    @ObservationIgnored private var notificationTask: Task<Void, Never>?
    @ObservationIgnored var watchRefreshTask: Task<Void, Never>?
    @ObservationIgnored let capturePanel = CapturePanelController()
    @ObservationIgnored let calendarService: CalendarService
    @ObservationIgnored private let notificationInbox = AsyncStream.makeStream(of: HelperNotification.self)
    @ObservationIgnored lazy var bridgeService = BridgeService(
        store: store,
        secrets: secrets,
        calendar: calendar,
        tokenProvider: { [calendarService, store] label in
            let accounts = try store.loadWorkspace().calendarAccounts
            guard let account = TeamsAccounts.match(label, in: accounts) else {
                throw CalendarError.reauthorizationNeeded(label)
            }
            return try await calendarService.accessToken(for: account)
        }
    )
    @ObservationIgnored lazy var helper = HelperProcess(
        service: bridgeService,
        onNotification: { [notificationInbox] method, params in
            notificationInbox.continuation.yield(HelperNotification(method: method, params: params))
        },
        onExit: { [weak self] detail in
            Task { @MainActor in self?.helperDidExit(detail) }
        }
    )

    /** Opens the on-disk database, falling back to memory so the app can still show the problem. */
    init(store: WorkStore? = nil, secrets: SecretStore = KeychainSecretStore()) {
        self.secrets = secrets
        if let store {
            self.store = store
        } else {
            do {
                self.store = WorkStore(database: try AppDatabase(url: AppDatabase.defaultURL()))
            } catch {
                self.store = WorkStore(database: try! AppDatabase())
                self.startupError = "Could not open the database: \(error.localizedDescription). Changes will not be saved."
            }
        }
        let settingsStore = self.store
        calendarService = CalendarService(store: self.store, secrets: secrets, settings: { (try? settingsStore.settings()) ?? AppSettings() })
        startObserving()
        startNotificationLoop()
        startClock()
        calendarService.startAutoRefresh()
    }

    deinit {
        clockTask?.cancel()
        notificationTask?.cancel()
        notificationInbox.continuation.finish()
    }

    private func startNotificationLoop() {
        let stream = notificationInbox.stream
        notificationTask = Task { @MainActor [weak self] in
            for await note in stream {
                guard let self else { return }
                handleHelperNotification(note.method, note.params)
            }
        }
    }

    private func startObserving() {
        cancellable = store.observe(
            onError: { [weak self] error in
                Task { @MainActor in self?.report(error) }
            },
            onChange: { [weak self] workspace in
                MainActor.assumeIsolated { self?.workspace = workspace }
            }
        )
    }

    private func startClock() {
        clockTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.now = Date()
                Task { await self?.runNextStepsIfDue() }
            }
        }
    }

    /** Shows a short message in the status bar. */
    func show(_ message: String) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    /** Reports an error in the status bar. */
    func report(_ error: Error) {
        show(error.localizedDescription)
    }

    /** Runs a throwing action and reports any failure. */
    func attempt(_ body: () throws -> Void) {
        do {
            try body()
        } catch {
            report(error)
        }
    }

    var sections: [QueueSection] {
        QueueRows.sections(for: screen, workspace: workspace, now: now, calendar: calendar, anchor: timelineAnchor, scope: scope)
    }

    var rows: [QueueRow] { QueueRows.flatten(sections) }

    var selectedRow: QueueRow? {
        guard let selectedRowID else { return nil }
        return rows.first { $0.id == selectedRowID }
    }

    var selectedTask: WorkTask? {
        guard let id = selectedRow?.taskID else { return nil }
        return workspace.tasksByID[id]
    }

    var selectedIgnored: IgnoredMessage? {
        guard let id = selectedRow?.ignoredID else { return nil }
        return workspace.ignored.first { $0.sourceMessageID == id }
    }

    var selectedReview: ReviewCard? {
        guard let id = selectedRow?.reviewID else { return nil }
        return workspace.reviews.first { $0.id == id }
    }

    var openReviewCount: Int { workspace.reviews.filter { $0.status == .open }.count }

    var recallCount: Int {
        QueueQueries.recall(workspace.tasks, now: now, windowDays: workspace.settings.deadlineWindowDays, calendar: calendar).count
    }

    var menuBarTitle: String {
        let attention = openReviewCount + recallCount
        return attention == 0 ? "4cus" : "4cus \(attention)"
    }

    var anySheetOpen: Bool {
        captureOpen || pasteOpen || parkTaskID != nil || fieldPrompt != nil || editingTaskID != nil || paletteOpen || deleteTaskID != nil || focusEditorOpen || restoreConfirmOpen || moveSheetOpen || shortcutsOpen || creationPrompt != nil
    }

    private func reconcileSelection(previous: Workspace) {
        let oldRows = QueueRows.flatten(QueueRows.sections(for: screen, workspace: previous, now: now, calendar: calendar, anchor: timelineAnchor, scope: scope))
        let newRows = rows
        guard let selected = selectedRowID else {
            selectedRowID = newRows.first?.id
            return
        }
        if newRows.contains(where: { $0.id == selected }) { return }
        let oldIndex = oldRows.firstIndex { $0.id == selected } ?? 0
        selectedRowID = newRows.isEmpty ? nil : newRows[min(oldIndex, newRows.count - 1)].id
    }

    /** Moves the selection by a number of rows, staying inside the list. */
    func moveSelection(by delta: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == selectedRowID } ?? (delta > 0 ? -1 : rows.count)
        let next = min(max(current + delta, 0), rows.count - 1)
        selectedRowID = rows[next].id
    }

    /** Resolves a typed character through the key map and runs the result. Returns true when handled. */
    func handleCharacter(_ character: String) -> Bool {
        guard let action = keyResolver.resolve(character, at: Date()) else {
            return character == "g"
        }
        perform(action)
        return true
    }

    /** Runs one key action against the current selection. */
    func perform(_ action: KeyAction) {
        switch action {
        case .moveDown: moveSelection(by: 1)
        case .moveUp: moveSelection(by: -1)
        case .go(let target): screen = target
        case .openPalette: paletteOpen = true
        case .capture: captureOpen = true
        case .setPriority(let priority): withSelectedTask { try setPriority(priority, for: $0) }
        case .editEstimate: withSelectedTask { fieldPrompt = FieldPrompt(kind: .estimate, taskID: $0.id) }
        case .editDeadline: withSelectedTask { fieldPrompt = FieldPrompt(kind: .deadline, taskID: $0.id) }
        case .park: withSelectedTask { parkTaskID = $0.id }
        case .done: withSelectedTask { try complete($0.id) }
        case .start: withSelectedTask { try start($0.id) }
        case .toggleAttention: withSelectedTask { try toggleAttention($0.id) }
        case .openContext: withSelectedTask { editingTaskID = $0.id }
        case .accept: acceptSelection()
        case .dismiss: dismissSelection()
        case .schedule: scheduleSelection()
        case .addFocusInterval: addFocusIntervalFromSelection()
        case .startSession: startSessionForSelection()
        case .pin: togglePinOnSelection()
        case .previousPeriod: if screen.isTimeline { shiftTimeline(by: -1) }
        case .nextPeriod: if screen.isTimeline { shiftTimeline(by: 1) }
        case .jumpToNow: jumpToNow()
        case .toggleMark: toggleMarkOnSelection()
        case .moveToProject: if !targetTaskIDs.isEmpty { moveSheetOpen = true }
        case .showShortcuts: shortcutsOpen = true
        }
    }

    /** The organization the selection or scope points at, used as the default for a new project. */
    var contextOrganizationID: UUID? {
        switch scope {
        case .organization(let id):
            return id
        case .project(let id):
            return workspace.project(id)?.organizationID
        case .all, .inbox:
            return selectedTask.flatMap { workspace.project($0.projectID)?.organizationID }
        }
    }

    /** The tasks a move applies to: every marked task in the list, or else the selected task. */
    var targetTaskIDs: [UUID] {
        var seen = Set<UUID>()
        let marked = rows.compactMap(\.taskID).filter { markedTaskIDs.contains($0) && seen.insert($0).inserted }
        if !marked.isEmpty { return marked }
        return selectedTask.map { [$0.id] } ?? []
    }

    /** Adds or removes a task from the marked set. */
    func toggleMark(_ taskID: UUID) {
        if markedTaskIDs.contains(taskID) {
            markedTaskIDs.remove(taskID)
        } else {
            markedTaskIDs.insert(taskID)
        }
    }

    /** Marks or unmarks the selected task, then moves the selection down one row. */
    private func toggleMarkOnSelection() {
        guard let task = selectedTask else { return }
        toggleMark(task.id)
        moveSelection(by: 1)
    }

    /** Moves tasks into a project, or into the Inbox when no project is given. */
    func moveTasks(_ taskIDs: [UUID], to projectID: UUID?) {
        attempt {
            for taskID in taskIDs {
                try assign(projectID: projectID, to: taskID)
            }
        }
        markedTaskIDs = []
        show("Moved \(taskIDs.count) to \(workspace.placeLabel(projectID: projectID))")
    }

    /** Creates an organization and returns its id. */
    @discardableResult
    func createOrganization(named name: String) throws -> UUID {
        let order = (workspace.organizations.map(\.sortOrder).max() ?? 0) + 1
        let organization = Organization(name: name, sortOrder: order)
        try store.save(organization)
        show("Created organization \(name)")
        return organization.id
    }

    /** Creates a project inside an organization and returns its id. */
    @discardableResult
    func createProject(named name: String, in organizationID: UUID) throws -> UUID {
        let order = (workspace.projects.filter { $0.organizationID == organizationID }.map(\.sortOrder).max() ?? -1) + 1
        let project = Project(organizationID: organizationID, name: name, sortOrder: order)
        try store.save(project)
        show("Created project \(name)")
        return project.id
    }

    /** Moves a project, with its tasks, into another organization. */
    func moveProject(_ projectID: UUID, to organizationID: UUID) throws {
        guard var project = workspace.project(projectID), project.organizationID != organizationID else { return }
        project.organizationID = organizationID
        project.sortOrder = (workspace.projects.filter { $0.organizationID == organizationID }.map(\.sortOrder).max() ?? -1) + 1
        try store.save(project)
    }

    func withSelectedTask(_ body: (WorkTask) throws -> Void) {
        guard let task = selectedTask else { return }
        attempt { try body(task) }
    }

    /** Sets a task's priority. */
    func setPriority(_ priority: Priority, for task: WorkTask) throws {
        try store.mutateTask(id: task.id) {
            $0.priority = priority
            $0.updatedAt = Date()
        }
    }

    /** Sets or clears a task's estimate in minutes. */
    func setEstimate(_ minutes: Int?, for taskID: UUID) throws {
        try store.mutateTask(id: taskID) {
            $0.estimateMinutes = minutes
            $0.updatedAt = Date()
        }
    }

    /** Sets or clears a task's deadline. */
    func setDeadline(_ deadline: Date?, for taskID: UUID) throws {
        try store.mutateTask(id: taskID) {
            $0.deadline = deadline
            $0.updatedAt = Date()
        }
    }

    /** Flips a task between deep and shallow attention. */
    func toggleAttention(_ taskID: UUID) throws {
        try store.mutateTask(id: taskID) {
            $0.attention = $0.attention == .deep ? .shallow : .deep
            $0.updatedAt = Date()
        }
    }

    /** Marks a task done. */
    func complete(_ taskID: UUID) throws {
        let task = try store.mutateTask(id: taskID) { try $0.complete(now: Date()) }
        show("Done: \(task.title)")
    }

    /** Moves a task into doing. */
    func start(_ taskID: UUID) throws {
        try store.mutateTask(id: taskID) { try $0.start(now: Date()) }
    }

    /** Puts a task back in the queue with a reason and a recall time. */
    func park(_ taskID: UUID, reason: String, recallInput: String) throws {
        let recall = RecallSchedule.resolve(recallInput, now: Date(), hour: workspace.settings.defaultRecallHour, calendar: calendar)
        try store.mutateTask(id: taskID) { try $0.park(reason: reason, recallAt: recall, now: Date()) }
        show("Parked until \(Formatters.dayAndClock(recall, calendar: calendar))")
    }

    /** Clears a parked task's recall after the user has seen it. */
    func acknowledge(_ taskID: UUID) throws {
        try store.mutateTask(id: taskID) { $0.acknowledgeRecall(now: Date()) }
    }

    /** Assigns a project to a task. */
    func assign(projectID: UUID?, to taskID: UUID) throws {
        try store.mutateTask(id: taskID) { $0.assign(projectID: projectID, now: Date()) }
    }

    /** Permanently removes a task. */
    func deleteTask(_ taskID: UUID) throws {
        try store.deleteTask(id: taskID)
    }

    /** Creates a task from the capture form. Returns the new task, or nil when the title is empty. */
    @discardableResult
    func capture(_ draft: CaptureDraft) -> WorkTask? {
        let created = Date()
        guard let task = draft.build(organizations: workspace.organizations, projects: workspace.projects, now: created, calendar: calendar) else {
            show("A title is required")
            return nil
        }
        do {
            try store.save(task)
            show("Added: \(task.title)")
            return task
        } catch {
            report(error)
            return nil
        }
    }

    private func acceptSelection() {
        guard let row = selectedRow else { return }
        if let reviewID = row.reviewID {
            attempt {
                let task = try store.acceptReview(id: reviewID, now: Date(), calendar: calendar)
                show(task.isParked ? "Accepted and parked: \(task.title)" : "Accepted: \(task.title)")
            }
        } else if row.isRecall, let taskID = row.taskID, let task = workspace.tasksByID[taskID], task.isParked {
            attempt { try acknowledge(taskID) }
        }
    }

    private func dismissSelection() {
        if let reviewID = selectedRow?.reviewID {
            attempt {
                try store.dismissReview(id: reviewID, now: Date())
                show("Dismissed")
            }
        } else if let task = selectedTask, task.status == .scheduled {
            unscheduleSelection()
        }
    }

    /** Opens the page of the app that carries a screen. */
    func showMainWindow() {
        if let openMainWindow {
            openMainWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.identifier?.rawValue.contains("main") == true {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /** Shows the floating capture panel above whatever app is in front. */
    func showCapturePanel() {
        capturePanel.show(model: self)
    }
}
