import SwiftUI

/** The detail pane for the selected review card or task. */
struct InspectorView: View {
    @Bindable var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let card = model.selectedReview {
                    ReviewDetail(card: card, workspace: model.workspace, calendar: model.calendar)
                } else if let message = model.selectedIgnored {
                    IgnoredDetail(message: message, calendar: model.calendar)
                } else if let task = model.selectedTask {
                    TaskDetail(
                        task: task,
                        workspace: model.workspace,
                        calendar: model.calendar,
                        now: model.now,
                        running: model.runningSessions.contains(task.id),
                        activity: model.sessionActivity[task.id],
                        onAskClaude: { model.openSession(for: task.id) }
                    )
                } else {
                    Text("Select an item")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

/** A labeled block of text that hides itself when empty. */
struct DetailBlock: View {
    let title: String
    let text: String

    var body: some View {
        if !text.isBlank {
            VStack(alignment: .leading, spacing: 3) {
                Text(title.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/** Shows what the model gathered for a review card. */
struct ReviewDetail: View {
    let card: ReviewCard
    let workspace: Workspace
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(card.suggestedTitle).font(.title3.weight(.semibold))
            Text(destination)
                .font(.callout)
                .foregroundStyle(.secondary)
            DetailBlock(title: "Summary", text: card.summary)
            DetailBlock(title: "Situation", text: card.context.situation)
            DetailBlock(title: "Why it matters", text: card.context.whyItMatters)
            DetailBlock(title: "Done when", text: card.context.doneWhen)
            DetailBlock(title: "Suggested next step", text: card.context.nextAction)
            DetailBlock(title: "Open questions", text: card.context.openQuestions.joined(separator: "\n"))
            DetailBlock(title: "Blocking question", text: card.blockingQuestion ?? "")
            if let existing = card.existingTaskID, let task = workspace.tasksByID[existing] {
                DetailBlock(title: "Continues", text: task.title)
            }
            SourceList(sources: card.context.sources, calendar: calendar)
            Text("a accept    u dismiss")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private var destination: String {
        let organization = workspace.organization(card.organizationID)?.name ?? ""
        let project = workspace.project(card.projectID)?.name
        let place = project.map { "\(organization) / \($0)" } ?? organization
        var parts = [place, card.suggestedPriority.label]
        if let minutes = card.suggestedEstimateMinutes { parts.append(Formatters.estimate(minutes)) }
        return parts.joined(separator: "   ")
    }
}

/** Explains why the model skipped a message. The message text itself is never stored. */
struct IgnoredDetail: View {
    let message: IgnoredMessage
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ignored by the model").font(.title3.weight(.semibold))
            Text("\(message.provider.displayName)   \(Formatters.dayAndClock(message.createdAt, calendar: calendar))")
                .font(.callout)
                .foregroundStyle(.secondary)
            DetailBlock(title: "Reason", text: message.reason.isBlank ? "The model judged this message not to be work." : message.reason)
            DetailBlock(title: "Source", text: message.sourceMessageID)
            Text("The message text is not kept. It will not be sent to the model again.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/** Shows a task's fields, context, and sessions. */
struct TaskDetail: View {
    let task: WorkTask
    let workspace: Workspace
    let calendar: Calendar
    let now: Date
    var running = false
    var activity: String?
    var onAskClaude: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(task.title).font(.title3.weight(.semibold))
            Text(summaryLine)
                .font(.callout)
                .foregroundStyle(.secondary)
            if let origin = workspace.origin(of: task) {
                Text("Came from \(origin.displayName)")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
            }
            claudeControl
            if task.isParked {
                DetailBlock(title: "Waiting for", text: task.parkedReason ?? "")
                if let recall = task.recallAt {
                    DetailBlock(title: "Recall", text: Formatters.dayAndClock(recall, calendar: calendar))
                }
            }
            if !task.blocks.isEmpty {
                DetailBlock(
                    title: task.pinned ? "Scheduled (pinned)" : "Scheduled",
                    text: task.blocks.map { "\(Formatters.day($0.start, calendar: calendar)) \(Formatters.range($0, calendar: calendar))" }.joined(separator: "\n")
                )
            }
            DetailBlock(title: "Situation", text: task.context.situation)
            DetailBlock(title: "Why it matters", text: task.context.whyItMatters)
            DetailBlock(title: "Done when", text: task.context.doneWhen)
            DetailBlock(title: "Next action", text: task.context.nextAction)
            DetailBlock(title: "Open questions", text: task.context.openQuestions.joined(separator: "\n"))
            SourceList(sources: task.context.sources, calendar: calendar)
            SessionList(sessions: workspace.sessions(for: task.id), calendar: calendar)
            Text("1-4 priority  e estimate  d deadline  s schedule  r park  x done  b start  m deep/shallow  c edit  i session")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private var claudeControl: some View {
        HStack(spacing: 10) {
            Button(claudeLabel, action: onAskClaude)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            if running, let activity {
                Text(activity)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var claudeLabel: String {
        if running { return "Claude is working: open session" }
        return workspace.sessions(for: task.id).isEmpty ? "Ask Claude" : "Open Claude session"
    }

    private var summaryLine: String {
        var parts = [workspace.locationLabel(of: task), task.priority.label, task.status.rawValue]
        if let minutes = task.estimateMinutes { parts.append(Formatters.estimate(minutes)) }
        if let deadline = task.deadline { parts.append("due " + Formatters.day(deadline, calendar: calendar)) }
        parts.append(task.attention.rawValue)
        return parts.joined(separator: "   ")
    }
}

/** Lists where a piece of work came from. */
struct SourceList: View {
    let sources: [SourceRef]
    let calendar: Calendar

    var body: some View {
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("SOURCES")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(source.provider.rawValue)  \(source.account)  \(source.thread)  \(Formatters.dayAndClock(source.time, calendar: calendar))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !source.quote.isBlank {
                            Text(source.quote)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                        if let link = source.link, let url = URL(string: link) {
                            Link(link, destination: url).font(.caption)
                        }
                    }
                }
            }
        }
    }
}

/** Lists the Claude sessions attached to a task. */
struct SessionList: View {
    let sessions: [WorkSession]
    let calendar: Calendar

    var body: some View {
        if !sessions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("SESSIONS")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(sessions) { session in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(session.origin.rawValue)  \(Formatters.dayAndClock(session.updatedAt, calendar: calendar))  \(session.messages.count) messages")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let last = session.messages.last {
                            Text(last.text)
                                .font(.callout)
                                .lineLimit(4)
                        }
                    }
                }
            }
        }
    }
}
