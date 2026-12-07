import SwiftUI

/** The Cmd-K overlay. Type to filter, arrows or Ctrl-N and Ctrl-P to move, Return to run. */
struct CommandPaletteView: View {
    @Bindable var model: AppModel

    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private var commands: [AppCommand] {
        AppCommand.matches(query, in: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Type a command", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($focused)
                .onSubmit { runHighlighted() }
                .onChange(of: query) { _, _ in highlighted = 0 }

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                            HStack {
                                Text(command.title)
                                Spacer()
                                Text(command.hint)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(index == highlighted ? Color.accentColor.opacity(0.25) : Color.clear)
                            .contentShape(Rectangle())
                            .id(command.id)
                            .onTapGesture {
                                highlighted = index
                                runHighlighted()
                            }
                        }
                        if commands.isEmpty {
                            Text("No matching command")
                                .foregroundStyle(.secondary)
                                .padding(12)
                        }
                    }
                }
                .frame(maxHeight: 320)
                .onChange(of: highlighted) { _, value in
                    if commands.indices.contains(value) {
                        proxy.scrollTo(commands[value].id)
                    }
                }
            }
        }
        .frame(width: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4)))
        .shadow(radius: 20)
        .onAppear { focused = true }
        .onExitCommand { model.paletteOpen = false }
        .onKeyPress(keys: [.downArrow, .upArrow]) { press in
            move(press.key == .downArrow ? 1 : -1)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "np"), phases: .down) { press in
            guard press.modifiers.contains(.control) else { return .ignored }
            move(press.characters == "n" ? 1 : -1)
            return .handled
        }
    }

    private func move(_ delta: Int) {
        guard !commands.isEmpty else { return }
        highlighted = min(max(highlighted + delta, 0), commands.count - 1)
    }

    private func runHighlighted() {
        guard commands.indices.contains(highlighted) else { return }
        let command = commands[highlighted]
        model.paletteOpen = false
        DispatchQueue.main.async { model.run(command) }
    }
}
