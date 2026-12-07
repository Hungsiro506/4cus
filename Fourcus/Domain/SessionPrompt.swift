import Foundation

/** Builds the text that opens a Claude session on a task. */
enum SessionPrompt {
    /** The context packet followed by the request to begin. */
    static func initial(for task: WorkTask, in workspace: Workspace, calendar: Calendar = .current) -> String {
        brief(for: task, in: workspace, calendar: calendar)
            + "\n\nRead the related work with the fourcus tools if it helps. Then tell me what you will do first, and start on the next action."
    }

    /** What the task is, where it came from, and what is already known. */
    static func brief(for task: WorkTask, in workspace: Workspace, calendar: Calendar = .current) -> String {
        var lines: [String] = []
        lines.append("Task: \(task.title)")
        lines.append("Where: \(workspace.locationLabel(of: task))")
        lines.append("Priority: P\(task.priority.rawValue)")
        if let deadline = task.deadline {
            lines.append("Deadline: \(Formatters.isoDay(deadline, calendar: calendar))")
        }
        if let estimate = task.estimateMinutes {
            lines.append("Estimate: \(Formatters.estimate(estimate))")
        }
        if let reason = task.parkedReason {
            lines.append("Parked because: \(reason)")
        }

        let context = task.context
        appendSection("Situation", context.situation, to: &lines)
        appendSection("Why it matters", context.whyItMatters, to: &lines)
        appendSection("Done when", context.doneWhen, to: &lines)
        appendSection("Next action", context.nextAction, to: &lines)

        if !context.openQuestions.isEmpty {
            lines.append("")
            lines.append("Open questions:")
            for question in context.openQuestions { lines.append("- \(question)") }
        }
        if !context.sources.isEmpty {
            lines.append("")
            lines.append("Sources:")
            for source in context.sources { lines.append("- " + describe(source)) }
        }

        return lines.joined(separator: "\n")
    }

    private static func appendSection(_ title: String, _ value: String, to lines: inout [String]) {
        guard !value.isBlank else { return }
        lines.append("")
        lines.append("\(title): \(value.trimmed)")
    }

    private static func describe(_ source: SourceRef) -> String {
        var parts = [source.provider.rawValue]
        if !source.thread.isBlank { parts.append(source.thread) }
        var text = parts.joined(separator: " ")
        if !source.quote.isBlank { text += ": \"\(source.quote.trimmed)\"" }
        if let link = source.link, !link.isBlank { text += " (\(link))" }
        return text
    }
}
