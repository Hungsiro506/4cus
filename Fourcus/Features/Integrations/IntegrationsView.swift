import SwiftUI

/** The home of everything that connects 4cus to the outside: the setup checklist, each chat service, Claude, and what the AI did. */
struct IntegrationsView: View {
    @Bindable var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                SetupChecklistView(model: model)
                SlackSetupCard(model: model)
                TeamsCard(model: model)
                WhatsAppCard(model: model)
                ClaudeCard(model: model)
                PasteCard(model: model)
                ActivitySection(model: model)
            }
            .padding(24)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
            return model.handleCharacter(press.characters) ? .handled : .ignored
        }
        .onAppear {
            model.refreshIntegrationEnvironment()
            focused = true
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Integrations").font(.title2.weight(.semibold))
            Text("Slack, Teams, and WhatsApp are listened to only in the conversations you pick, and only messages that tag you reach the model. The model writes review cards. Claude works on tasks you accepted.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/** A titled box that groups one integration. */
struct IntegrationCard<Content: View>: View {
    let title: String
    let status: String
    let content: Content

    init(title: String, status: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.status = status
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
    }
}

/** The ordered list of what is done and what is missing. */
struct SetupChecklistView: View {
    @Bindable var model: AppModel

    var body: some View {
        IntegrationCard(title: "Setup", status: model.integrationSummary) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(IntegrationChecklist.steps(model.integrationInputs)) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(step.state.label)
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .foregroundStyle(color(step.state))
                            .frame(width: 52, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(step.title)
                            Text(step.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        if let action = step.action {
                            Button(step.actionLabel) { model.runIntegration(action) }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func color(_ state: IntegrationStepState) -> Color {
        switch state {
        case .done: return .green
        case .todo: return .secondary
        case .attention: return .orange
        }
    }
}

/** What the AI has done, with a way into the Review screen. */
struct ActivitySection: View {
    @Bindable var model: AppModel

    var body: some View {
        IntegrationCard(title: "AI activity", status: "") {
            let reviews = model.workspace.reviews
            HStack(spacing: 24) {
                counter("Waiting", reviews.filter { $0.status == .open }.count)
                counter("Accepted", reviews.filter { $0.status == .accepted }.count)
                counter("Dismissed", reviews.filter { $0.status == .dismissed }.count)
                counter("Ignored", model.workspace.ignored.count)
                Spacer()
                Button("Open Review") { model.screen = .review }
            }
            Text("Accepted cards became normal tasks. Dismissed and ignored messages are never sent to the model again.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func counter(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(value)").font(.title3.monospacedDigit().weight(.semibold))
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }
}
