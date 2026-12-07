import SwiftUI

/** The main window: screen tabs, the active screen, and a status line of key hints. */
struct RootView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            statusBar
        }
        .overlay(alignment: .top) {
            if model.paletteOpen {
                CommandPaletteView(model: model)
                    .padding(.top, 70)
            }
        }
        .sheet(isPresented: $model.captureOpen) {
            CaptureView(model: model) { model.captureOpen = false }
        }
        .sheet(item: parkBinding) { item in
            ParkSheet(model: model, taskID: item.id)
        }
        .sheet(item: $model.fieldPrompt) { prompt in
            FieldPromptSheet(model: model, prompt: prompt)
        }
        .sheet(isPresented: $model.moveSheetOpen) {
            MoveToProjectSheet(model: model)
        }
        .sheet(isPresented: $model.shortcutsOpen) {
            ShortcutsSheet()
        }
        .sheet(item: $model.creationPrompt) { prompt in
            CreateNameSheet(model: model, prompt: prompt) { id, created in
                if case .project = created {
                    model.scope = .project(id)
                } else {
                    model.scope = .organization(id)
                }
            }
        }
        .sheet(isPresented: $model.focusEditorOpen) {
            FocusIntervalSheet(model: model)
        }
        .sheet(isPresented: $model.pasteOpen) {
            PasteThreadSheet(model: model)
        }
        .sheet(item: editBinding) { item in
            TaskEditorSheet(model: model, taskID: item.id)
        }
        .sheet(item: sessionBinding) { item in
            SessionView(model: model, taskID: item.id)
        }
        .alert("Delete this task?", isPresented: deleteBinding) {
            Button("Delete", role: .destructive) {
                if let id = model.deleteTaskID {
                    model.attempt { try model.deleteTask(id) }
                }
                model.deleteTaskID = nil
            }
            Button("Cancel", role: .cancel) { model.deleteTaskID = nil }
        }
        .alert("Restore from snapshot?", isPresented: $model.restoreConfirmOpen) {
            Button("Restore", role: .destructive) { model.restoreSnapshot() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tasks, projects, and organizations are replaced with the snapshot folder's contents. Calendars and keys stay as they are.")
        }
        .background(
            Button("Palette") { model.paletteOpen.toggle() }
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0)
        )
    }

    private struct Identified: Identifiable {
        var id: UUID
    }

    private var parkBinding: Binding<Identified?> {
        Binding(
            get: { model.parkTaskID.map(Identified.init) },
            set: { model.parkTaskID = $0?.id }
        )
    }

    private var editBinding: Binding<Identified?> {
        Binding(
            get: { model.editingTaskID.map(Identified.init) },
            set: { model.editingTaskID = $0?.id }
        )
    }

    private var sessionBinding: Binding<Identified?> {
        Binding(
            get: { model.sessionTaskID.map(Identified.init) },
            set: { model.sessionTaskID = $0?.id }
        )
    }

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { model.deleteTaskID != nil },
            set: { if !$0 { model.deleteTaskID = nil } }
        )
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text("4cus")
                .font(.headline)
                .padding(.trailing, 12)
            ForEach(Screen.allCases, id: \.self) { screen in
                Button {
                    model.screen = screen
                } label: {
                    Text(tabTitle(screen))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(model.screen == screen ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("Cmd-K commands    n new    ? keys    g then t q i r w d n")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        if let error = model.startupError {
            Text(error)
                .foregroundStyle(.red)
                .padding()
        }
        switch model.screen {
        case .today, .remaining, .inbox, .review:
            QueueScreenView(model: model)
        case .week, .day:
            TimelineScreenView(model: model)
        case .integrations:
            IntegrationsView(model: model)
        }
    }

    private var statusBar: some View {
        HStack {
            Text(model.notice ?? hint)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(model.notice == nil ? .secondary : .primary)
            Spacer()
            Button(model.integrationSummary) { model.screen = .integrations }
                .buttonStyle(.plain)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(statusTint)
            Text("Review \(model.openReviewCount)   Recall \(model.recallCount)")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private func tabTitle(_ screen: Screen) -> String {
        guard screen == .review, model.openReviewCount > 0 else { return screen.title }
        return "\(screen.title) \(model.openReviewCount)"
    }

    private var statusTint: Color {
        let inputs = model.integrationInputs
        if inputs.paused || !IntegrationChecklist.troubled(inputs).isEmpty { return .orange }
        return IntegrationChecklist.isReady(inputs) ? .secondary : .primary
    }

    private var hint: String {
        if model.placement != nil {
            return "Up/Down move   Left/Right day   Return place   Esc cancel"
        }
        if model.proposal != nil {
            return "Return apply the proposal   Esc discard"
        }
        if model.selectedReview != nil {
            return "a accept   u dismiss   j/k move   Cmd-K commands"
        }
        if model.selectedIgnored != nil {
            return "j/k move   g t today   Cmd-K commands"
        }
        if model.screen == .integrations {
            return "Cmd-K commands   g t today   g r review"
        }
        if model.selectedTask != nil {
            return "1-4 priority   e estimate   d deadline   space mark   o move   s schedule   r park   x done   c edit   i claude   ? keys"
        }
        return "n new task   g t today   ? keys   Cmd-K commands"
    }
}
