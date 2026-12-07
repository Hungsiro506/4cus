import SwiftUI

/** Defines the focus intervals the timeline shows and the planner protects for deep work. */
struct FocusIntervalSheet: View {
    @Bindable var model: AppModel

    @State private var label = "Focus"
    @State private var days = "mon-fri"
    @State private var start = "10:00"
    @State private var end = "12:00"
    @State private var selectedID: UUID?
    @FocusState private var focused: Field?

    private enum Field {
        case label
        case days
        case start
        case end
    }

    private var intervals: [FocusInterval] {
        model.workspace.focusIntervals.sorted { lhs, rhs in
            if lhs.startMinute != rhs.startMinute { return lhs.startMinute < rhs.startMinute }
            return lhs.label < rhs.label
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Focus intervals").font(.headline)
            Text("Raycast does the blocking. These only mark the time on the timeline and steer deep work into it.")
                .font(.caption)
                .foregroundStyle(.secondary)

            List(selection: $selectedID) {
                ForEach(intervals) { interval in
                    HStack {
                        Text(interval.label)
                        Spacer()
                        Text(FocusIntervalParser.describe(interval, calendar: model.calendar))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .tag(interval.id)
                }
            }
            .frame(height: 140)
            HStack {
                Button("Remove selected") { removeSelected() }
                    .disabled(selectedID == nil)
                Spacer()
            }

            Divider()

            HStack(alignment: .top, spacing: 10) {
                field("Label", text: $label, width: 120, id: .label)
                field("Days", text: $days, width: 160, id: .days)
                field("Start", text: $start, width: 70, id: .start)
                field("End", text: $end, width: 70, id: .end)
            }
            Text("Days: mon-fri, mon,wed,fri, daily, weekdays, or a date such as 2026-12-05, tomorrow, +3d")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Text("Return add    Esc close")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Close") { model.focusEditorOpen = false }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { add() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 560)
        .onAppear { focused = .label }
        .onSubmit { add() }
    }

    private func field(_ name: String, text: Binding<String>, width: CGFloat, id: Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            TextField("", text: text)
                .textFieldStyle(.roundedBorder)
                .frame(width: width)
                .focused($focused, equals: id)
        }
    }

    private func add() {
        switch FocusIntervalParser.make(label: label, days: days, start: start, end: end, now: Date(), calendar: model.calendar) {
        case .success(let interval):
            model.attempt { try model.store.save(interval) }
            model.show("Added \(interval.label)")
        case .failure(let error):
            model.show(error.localizedDescription)
        }
    }

    private func removeSelected() {
        guard let selectedID else { return }
        model.attempt { try model.store.deleteFocusInterval(id: selectedID) }
        self.selectedID = nil
    }
}
