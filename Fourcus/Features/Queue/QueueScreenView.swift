import SwiftUI

/** The keyboard-driven list screens: Today, Remaining, and Inbox. */
struct QueueScreenView: View {
    @Bindable var model: AppModel

    var body: some View {
        HSplitView {
            ScopeSidebarView(model: model)
                .frame(minWidth: 180, idealWidth: 210, maxWidth: 280)
            QueueListView(model: model)
                .frame(minWidth: 440)
            InspectorView(model: model)
                .frame(minWidth: 300, idealWidth: 380)
        }
    }
}

/** The selectable list shared by the queue screens and the timeline sidebar. It owns keyboard focus. */
struct QueueListView: View {
    @Bindable var model: AppModel
    @FocusState private var listFocused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    ForEach(model.sections) { section in
                        sectionHeader(section)
                        ForEach(section.rows) { row in
                            QueueRowView(
                                row: row,
                                workspace: model.workspace,
                                calendar: model.calendar,
                                now: model.now,
                                selected: row.id == model.selectedRowID,
                                marked: row.taskID.map { model.markedTaskIDs.contains($0) } ?? false
                            )
                            .id(row.id)
                            .onTapGesture { model.selectedRowID = row.id }
                        }
                        if section.rows.isEmpty {
                            Text(emptyText(for: section))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in handle(press) }
            .onChange(of: model.selectedRowID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            .onChange(of: model.anySheetOpen) { _, open in
                if !open { listFocused = true }
            }
            .onAppear { listFocused = true }
        }
    }

    private func sectionHeader(_ section: QueueSection) -> some View {
        HStack {
            Text(section.title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("\(section.rows.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func emptyText(for section: QueueSection) -> String {
        switch section.id {
        case "review": return IntegrationChecklist.reviewHint(model.integrationInputs)
        case "ignored": return "Nothing ignored yet. Messages the model judged not to be work are listed here."
        case "recall": return "Nothing to recall"
        case "today": return "Nothing scheduled today. Press g w to plan the week"
        case "remaining": return "The queue is empty"
        case "timeline": return "Nothing placed in this period. Select a task and press s"
        default: return "Empty"
        }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        if model.placement != nil { return handlePlacement(press) }
        if model.proposal != nil, let result = handleProposal(press) { return result }
        if !press.modifiers.isDisjoint(with: [.command, .control, .option]) { return .ignored }
        switch press.key {
        case .downArrow:
            model.moveSelection(by: 1)
            return .handled
        case .upArrow:
            model.moveSelection(by: -1)
            return .handled
        case .escape where !model.markedTaskIDs.isEmpty:
            model.markedTaskIDs = []
            return .handled
        case .leftArrow where model.screen.isTimeline:
            model.shiftTimeline(by: -1)
            return .handled
        case .rightArrow where model.screen.isTimeline:
            model.shiftTimeline(by: 1)
            return .handled
        case .return:
            if let task = model.selectedTask {
                model.editingTaskID = task.id
            } else if model.selectedReview != nil {
                model.perform(.accept)
            }
            return .handled
        default:
            return model.handleCharacter(press.characters) ? .handled : .ignored
        }
    }

    private func handlePlacement(_ press: KeyPress) -> KeyPress.Result {
        let large = press.modifiers.contains(.shift)
        switch press.key {
        case .upArrow:
            model.movePlacement(steps: -1, large: large)
        case .downArrow:
            model.movePlacement(steps: 1, large: large)
        case .leftArrow:
            model.movePlacement(days: -1)
        case .rightArrow:
            model.movePlacement(days: 1)
        case .return:
            model.commitPlacement()
        case .escape:
            model.cancelPlacement()
        default:
            switch press.characters.lowercased() {
            case "k": model.movePlacement(steps: -1, large: large)
            case "j": model.movePlacement(steps: 1, large: large)
            case "h": model.movePlacement(days: -1)
            case "l": model.movePlacement(days: 1)
            case "+", "=": model.resizePlacement(steps: 1)
            case "-": model.resizePlacement(steps: -1)
            default: break
            }
        }
        return .handled
    }

    private func handleProposal(_ press: KeyPress) -> KeyPress.Result? {
        switch press.key {
        case .return:
            model.applyProposal()
            return .handled
        case .escape:
            model.discardProposal()
            return .handled
        default:
            return nil
        }
    }
}

/** One line in a queue list. */
struct QueueRowView: View {
    let row: QueueRow
    let workspace: Workspace
    let calendar: Calendar
    let now: Date
    let selected: Bool
    var marked = false

    var body: some View {
        HStack(spacing: 10) {
            content
            if marked {
                Text("marked")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color.accentColor.opacity(0.22) : marked ? Color.orange.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var content: some View {
        switch row.kind {
        case .ignored(let id):
            if let message = workspace.ignored.first(where: { $0.sourceMessageID == id }) {
                tag(message.provider.displayName.uppercased(), width: 70)
                Text(message.reason.isBlank ? "Not work" : message.reason)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(Formatters.dayAndClock(message.createdAt, calendar: calendar))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .review(let id):
            if let card = workspace.reviews.first(where: { $0.id == id }) {
                tag(card.kind == .nextStep ? "NEXT" : card.provider.displayName.uppercased(), width: 70)
                Text(card.suggestedTitle).lineLimit(1)
                Spacer(minLength: 8)
                Text(workspace.organization(card.organizationID)?.name ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .recall(let id):
            if let task = workspace.tasksByID[id] {
                let items = QueueQueries.recall([task], now: now, windowDays: workspace.settings.deadlineWindowDays, calendar: calendar)
                tag(task.priority.label, width: 70)
                Text(task.title).lineLimit(1)
                badges(task)
                placeText(task)
                Spacer(minLength: 8)
                Text(recallDetail(items.first?.reasons ?? []))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        case .scheduled(let id), .remaining(let id), .inbox(let id):
            if let task = workspace.tasksByID[id] {
                tag(task.priority.label, width: 70)
                Text(task.title)
                    .lineLimit(1)
                    .foregroundStyle(task.isParked ? .secondary : .primary)
                badges(task)
                placeText(task)
                if task.attention == .deep {
                    Text("deep").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                trailing(task)
            }
        }
    }

    private func placeText(_ task: WorkTask) -> some View {
        Text(workspace.locationLabel(of: task))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    @ViewBuilder
    private func badges(_ task: WorkTask) -> some View {
        if let origin = workspace.origin(of: task) {
            badge(origin.displayName)
        }
        if !workspace.sessions(for: task.id).isEmpty {
            badge("Claude session")
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
    }

    private func tag(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .font(.system(.caption, design: .monospaced).weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: width, alignment: .leading)
    }

    @ViewBuilder
    private func trailing(_ task: WorkTask) -> some View {
        if task.isParked {
            Text("waiting: \(task.parkedReason ?? "")")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            if let minutes = task.estimateMinutes {
                Text(Formatters.estimate(minutes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let deadline = task.deadline {
                Text("due " + Formatters.day(deadline, calendar: calendar))
                    .font(.caption)
                    .foregroundStyle(deadline < now ? .red : .secondary)
            }
            if let start = task.scheduledStart, task.status == .scheduled || task.status == .doing {
                Text(Formatters.clock(start, calendar: calendar))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func recallDetail(_ reasons: [RecallItem.Reason]) -> String {
        reasons.map { reason in
            switch reason {
            case .parked(let text): return "back: \(text)"
            case .deadline(let date): return date < now ? "overdue" : "due " + Formatters.day(date, calendar: calendar)
            }
        }
        .joined(separator: "  ")
    }
}
