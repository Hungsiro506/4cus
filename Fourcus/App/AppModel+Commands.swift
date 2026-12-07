import AppKit
import Foundation

extension AppModel {
    /** Runs a palette command. */
    func run(_ command: AppCommand) {
        switch command {
        case .goToday: screen = .today
        case .goRemaining: screen = .remaining
        case .goInbox: screen = .inbox
        case .goReview: screen = .review
        case .goIntegrations: screen = .integrations
        case .goWeek: screen = .week
        case .goDay: screen = .day
        case .newTask: captureOpen = true
        case .editTask: perform(.openContext)
        case .markDone: perform(.done)
        case .parkTask: perform(.park)
        case .startTask: perform(.start)
        case .toggleAttention: perform(.toggleAttention)
        case .deleteTask: deleteTaskID = selectedTask?.id
        case .acceptReview: perform(.accept)
        case .dismissReview: perform(.dismiss)
        case .scheduleTask: perform(.schedule)
        case .pinTask: perform(.pin)
        case .unscheduleTask: unscheduleSelection()
        case .proposeDeepWorkPlan: proposePlan(mode: .deepWork)
        case .proposeParallelPlan: proposePlan(mode: .parallel)
        case .addFocusInterval: focusEditorOpen = true
        case .refreshCalendars:
            show("Refreshing calendars")
            Task { await calendarService.refreshAll(updateCalendarList: true) }
        case .saveSnapshot: saveSnapshot()
        case .restoreSnapshot: restoreConfirmOpen = true
        case .pasteThread: pasteOpen = true
        case .pauseListeners: setListenersPaused(true)
        case .resumeListeners: setListenersPaused(false)
        case .openSettings: openSettings(tab: settingsTab)
        case .newOrganization: creationPrompt = .organization
        case .newProject: creationPrompt = .project(organizationID: contextOrganizationID)
        case .moveToProject: perform(.moveToProject)
        case .showShortcuts: shortcutsOpen = true
        case .askClaude: perform(.startSession)
        case .setUpSlack: screen = .integrations
        }
    }

    /** Registers the global hotkeys for capture and for opening Today. */
    func registerHotkeys() {
        let modifiers = 0x1000 | 0x0800
        HotkeyCenter.shared.register(id: HotkeyID.capture, keyCode: 49, modifiers: modifiers) { [weak self] in
            Task { @MainActor in self?.showCapturePanel() }
        }
        HotkeyCenter.shared.register(id: HotkeyID.today, keyCode: 17, modifiers: modifiers) { [weak self] in
            Task { @MainActor in
                self?.screen = .today
                self?.showMainWindow()
            }
        }
    }

    /** Applies a change to the settings record. */
    func updateSettings(_ change: (inout AppSettings) -> Void) {
        var settings = workspace.settings
        change(&settings)
        attempt { try store.saveSettings(settings) }
    }
}
