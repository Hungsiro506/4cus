import SwiftUI

/** The day or week Gantt: working hours, focus time, calendar busy time, and task blocks. */
struct GanttView: View {
    @Bindable var model: AppModel

    private let pointsPerHour: CGFloat = 54
    private let gutterWidth: CGFloat = 46

    private var pointsPerMinute: CGFloat { pointsPerHour / 60 }

    var body: some View {
        let days = model.timelineDays
        let workspace = model.workspace
        let blocks = GanttBuilder.allBlocks(workspace: workspace, proposal: model.proposal, placement: model.placement)
        let range = TimelineLayout.visibleMinutes(days: days, workingHours: workspace.settings.workingHours, blocks: blocks, calendar: model.calendar)
        let columns = days.map {
            GanttBuilder.day($0, workspace: workspace, proposal: model.proposal, placement: model.placement, calendar: model.calendar)
        }

        VStack(spacing: 0) {
            banner
            Divider()
            header(columns)
            Divider()
            ScrollView {
                HStack(alignment: .top, spacing: 0) {
                    hourGutter(range)
                    ForEach(columns) { column in
                        GanttColumn(
                            column: column,
                            range: range,
                            pointsPerMinute: pointsPerMinute,
                            selectedTaskID: model.selectedTask?.id,
                            organizations: workspace.organizations,
                            nowMinute: nowMinute(on: column.day),
                            conflict: model.placementConflictText != nil
                        )
                    }
                }
            }
        }
    }

    private func nowMinute(on day: Date) -> Int? {
        guard model.calendar.isDate(model.now, inSameDayAs: day) else { return nil }
        return TimelineLayout.minuteOfDay(model.now, on: day, calendar: model.calendar)
    }

    private func header(_ columns: [GanttDay]) -> some View {
        HStack(spacing: 0) {
            Spacer().frame(width: gutterWidth)
            ForEach(columns) { column in
                let today = model.calendar.isDate(model.now, inSameDayAs: column.day)
                Text(Formatters.day(column.day, calendar: model.calendar))
                    .font(.caption.weight(today ? .bold : .regular))
                    .foregroundStyle(today ? Color.accentColor : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
            }
        }
    }

    private func hourGutter(_ range: MinuteRange) -> some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
            ForEach(Array(stride(from: range.start, through: range.end, by: 60)), id: \.self) { minute in
                Text(Formatters.minuteOfDay(minute % 1440 == 0 && minute > 0 ? 0 : minute))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 4)
                    .offset(y: CGFloat(minute - range.start) * pointsPerMinute - 6)
            }
        }
        .frame(width: gutterWidth, height: CGFloat(range.length) * pointsPerMinute)
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(bannerTitle)
                .font(.callout.weight(.semibold))
            Text(bannerHint)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var bannerTitle: String {
        let calendar = model.calendar
        if let draft = model.placement {
            let title = model.workspace.tasksByID[draft.taskID]?.title ?? ""
            var line = "Placing \(title)  \(Formatters.dayAndClock(draft.start, calendar: calendar)) to \(Formatters.clock(draft.block.end, calendar: calendar))"
            if let conflict = model.placementConflictText {
                line += "  (\(conflict))"
            }
            return line
        }
        if let proposal = model.proposal {
            let missed = proposal.plan.placements.filter(\.missesDeadline).count
            let left = proposal.plan.unplaced.count
            return "Proposal, \(proposal.mode.label): \(proposal.plan.placements.count) placed, \(left) left out, \(missed) past deadline"
        }
        let days = model.timelineDays
        guard let first = days.first, let last = days.last else { return "" }
        let span = first == last ? Formatters.day(first, calendar: calendar) : "\(Formatters.day(first, calendar: calendar)) to \(Formatters.day(last, calendar: calendar))"
        return "\(span)   \(model.workspace.settings.scheduleMode.label)"
    }

    private var bannerHint: String {
        if model.placement != nil {
            return "Up/Down 15 min (Shift 1 h)   Left/Right day   + - length   Return place and pin   Esc cancel"
        }
        if model.proposal != nil {
            return "Return apply   Esc discard   dashed blocks are proposed"
        }
        return "h l period   t now   s place   p pin   u unschedule   f focus   Cmd-K plan"
    }
}

/** One day of the Gantt. */
private struct GanttColumn: View {
    let column: GanttDay
    let range: MinuteRange
    let pointsPerMinute: CGFloat
    let selectedTaskID: UUID?
    let organizations: [Organization]
    let nowMinute: Int?
    let conflict: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let working = column.working {
                band(working, fill: Color.secondary.opacity(0.07))
            }
            ForEach(column.focus) { focus in
                band(focus.minutes, fill: Color.blue.opacity(0.14))
                Text(focus.label)
                    .font(.system(size: 9))
                    .foregroundStyle(.blue)
                    .padding(.leading, 3)
                    .offset(y: y(focus.minutes.start))
            }
            ForEach(Array(column.busy.enumerated()), id: \.offset) { _, busy in
                band(busy, fill: Color.gray.opacity(0.35))
            }
            ForEach(Array(stride(from: range.start, to: range.end, by: 60)), id: \.self) { minute in
                Rectangle()
                    .fill(Color.secondary.opacity(0.15))
                    .frame(height: 1)
                    .frame(maxWidth: .infinity)
                    .offset(y: y(minute))
            }
            ForEach(column.blocks) { block in
                blockView(block)
            }
            if let nowMinute, nowMinute >= range.start, nowMinute <= range.end {
                Rectangle()
                    .fill(Color.red)
                    .frame(height: 1.5)
                    .frame(maxWidth: .infinity)
                    .offset(y: y(nowMinute))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: CGFloat(range.length) * pointsPerMinute, alignment: .top)
        .clipped()
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 1)
        }
    }

    private func y(_ minute: Int) -> CGFloat {
        CGFloat(minute - range.start) * pointsPerMinute
    }

    private func band(_ minutes: MinuteRange, fill: Color) -> some View {
        Rectangle()
            .fill(fill)
            .frame(maxWidth: .infinity)
            .frame(height: max(CGFloat(minutes.length) * pointsPerMinute, 1))
            .offset(y: y(minutes.start))
    }

    private func blockView(_ block: GanttBlock) -> some View {
        let hue = OrgPalette.hue(for: block.organizationID, organizations: organizations)
        let color = block.late ? Color.red : Color(hue: hue, saturation: 0.6, brightness: 0.85)
        let selected = block.taskID == selectedTaskID && block.style == .solid
        let dashed = block.style == .ghost
        let draftColor = block.style == .draft ? (conflict ? Color.orange : Color.accentColor) : color
        let height = max(CGFloat(block.minutes.length) * pointsPerMinute, 16)

        return Text(label(for: block))
            .font(.caption)
            .lineLimit(max(Int(height / 14), 1))
            .padding(.horizontal, 4)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: height, alignment: .top)
            .background(draftColor.opacity(dashed ? 0.12 : 0.32), in: RoundedRectangle(cornerRadius: 3))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(
                        selected || block.style == .draft ? Color.accentColor : draftColor,
                        style: StrokeStyle(lineWidth: selected || block.style == .draft ? 2.5 : 1, dash: dashed ? [4, 3] : [])
                    )
            )
            .padding(.horizontal, 2)
            .offset(y: y(block.minutes.start))
    }

    private func label(for block: GanttBlock) -> String {
        block.pinned ? "\(block.title) (pinned)" : block.title
    }
}
