import SwiftUI

/** A quick reference for every key the queue and timeline screens respond to. */
struct ShortcutsSheet: View {
    private struct Shortcut: Identifiable {
        var keys: String
        var action: String

        var id: String { keys }
    }

    private struct Group: Identifiable {
        var title: String
        var shortcuts: [Shortcut]

        var id: String { title }
    }

    private static let groups: [Group] = [
        Group(title: "Move", shortcuts: [
            Shortcut(keys: "j  k", action: "Down and up"),
            Shortcut(keys: "g then t q i r w d n", action: "Go to Today, Remaining, Inbox, Review, Week, Day, Integrations"),
            Shortcut(keys: "h  l", action: "Earlier and later period on the timeline"),
            Shortcut(keys: "t", action: "Jump to now"),
        ]),
        Group(title: "Tasks", shortcuts: [
            Shortcut(keys: "n", action: "New task"),
            Shortcut(keys: "c  Return", action: "Edit task and context"),
            Shortcut(keys: "1  2  3  4", action: "Set priority"),
            Shortcut(keys: "e  d", action: "Estimate and deadline"),
            Shortcut(keys: "m", action: "Toggle deep or shallow"),
            Shortcut(keys: "b  x  r", action: "Start, done, park"),
        ]),
        Group(title: "Projects", shortcuts: [
            Shortcut(keys: "Space", action: "Mark or unmark the task, then move down"),
            Shortcut(keys: "o", action: "Move marked tasks, or the selected task, to a project"),
            Shortcut(keys: "Esc", action: "Clear marks"),
        ]),
        Group(title: "Timeline", shortcuts: [
            Shortcut(keys: "s", action: "Place on the timeline"),
            Shortcut(keys: "f", action: "Add a focus interval"),
            Shortcut(keys: "p", action: "Pin or unpin"),
        ]),
        Group(title: "Claude", shortcuts: [
            Shortcut(keys: "i", action: "Ask Claude about the selected task, or reopen its session"),
        ]),
        Group(title: "Review", shortcuts: [
            Shortcut(keys: "a", action: "Accept"),
            Shortcut(keys: "u", action: "Dismiss"),
        ]),
        Group(title: "App", shortcuts: [
            Shortcut(keys: "Cmd-K", action: "Command palette"),
            Shortcut(keys: "?", action: "This list"),
            Shortcut(keys: "Cmd-,", action: "Settings"),
        ]),
    ]

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard shortcuts")
                .font(.headline)
            ForEach(Self.groups) { group in
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.title.uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(group.shortcuts) { shortcut in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(shortcut.keys)
                                .font(.system(.callout, design: .monospaced))
                                .frame(width: 170, alignment: .leading)
                            Text(shortcut.action)
                                .font(.callout)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onExitCommand { dismiss() }
    }
}
