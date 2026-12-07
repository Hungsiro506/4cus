import SwiftUI

/** Keeps the app alive in the menu bar after the window closes so global hotkeys keep working. */
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct FourcusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        let model = AppModel()
        model.registerHotkeys()
        model.startWatchers()
        _model = State(initialValue: model)
    }

    var body: some Scene {
        Window("4cus", id: "main") {
            RootView(model: model)
                .frame(minWidth: 960, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New task") { model.captureOpen = true }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save snapshot") { model.saveSnapshot() }
                    .keyboardShortcut("s", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(model: model)
        }
    }
}

/** The menu bar title. It also hands the window-opening action to the model. */
struct MenuBarLabel: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.menuBarTitle)
            .onAppear {
                model.openMainWindow = { openWindow(id: "main") }
            }
    }
}

/** The menu bar dropdown. */
struct MenuBarContent: View {
    @Bindable var model: AppModel

    var body: some View {
        Button("Open Today") {
            model.screen = .today
            model.showMainWindow()
        }
        Button("Capture task") { model.showCapturePanel() }
        Divider()
        Text("Review \(model.openReviewCount)   Recall \(model.recallCount)")
        ForEach(topRecall, id: \.id) { item in
            Text(item.task.title)
        }
        Divider()
        Button("Quit 4cus") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var topRecall: [RecallItem] {
        Array(QueueQueries.recall(model.workspace.tasks, now: model.now, windowDays: model.workspace.settings.deadlineWindowDays, calendar: model.calendar).prefix(5))
    }
}
