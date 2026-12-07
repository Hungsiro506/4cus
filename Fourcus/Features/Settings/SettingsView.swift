import SwiftUI

/** The settings window. */
struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            OrganizationsSettingsView(model: model)
                .tabItem { Text("Organizations") }
                .tag(SettingsTab.organizations)
            CalendarsSettingsView(model: model)
                .tabItem { Text("Calendars") }
                .tag(SettingsTab.calendars)
            WatchSettingsView(model: model)
                .tabItem { Text("Watch") }
                .tag(SettingsTab.watch)
            ConversationsSettingsView(model: model)
                .tabItem { Text("Conversations") }
                .tag(SettingsTab.conversations)
            DataSettingsView(model: model)
                .tabItem { Text("Data") }
                .tag(SettingsTab.data)
            GeneralSettingsView(model: model)
                .tabItem { Text("General") }
                .tag(SettingsTab.general)
        }
        .frame(width: 760, height: 520)
        .padding(12)
    }
}

/** Organizations and their projects. Personal can be renamed but not removed. */
struct OrganizationsSettingsView: View {
    @Bindable var model: AppModel

    enum Selection: Hashable {
        case organization(UUID)
        case project(UUID)
    }

    @State private var selection: Selection?
    @State private var creation: CreationPrompt?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(model.workspace.organizations) { organization in
                        Section(organization.name + (organization.isPersonal ? " (built in)" : "")) {
                            Text(organization.name)
                                .tag(Selection.organization(organization.id))
                            ForEach(model.workspace.projects.filter { $0.organizationID == organization.id }) { project in
                                Text("    " + project.name)
                                    .tag(Selection.project(project.id))
                            }
                        }
                    }
                }
                Divider()
                HStack {
                    Button("Add organization") { creation = .organization }
                    Button("Add project") { creation = .project(organizationID: selectedOrganizationID) }
                    Spacer()
                    Button("Delete") { deleteSelection() }
                        .disabled(!canDelete)
                }
                .padding(8)
            }
            .frame(minWidth: 240, maxWidth: 280)

            detail
                .frame(minWidth: 380)
        }
        .sheet(item: $creation) { prompt in
            CreateNameSheet(model: model, prompt: prompt) { id, created in
                if case .project = created {
                    selection = .project(id)
                } else {
                    selection = .organization(id)
                }
            }
        }
    }

    private var selectedOrganizationID: UUID? {
        switch selection {
        case .organization(let id): return id
        case .project(let id): return model.workspace.project(id)?.organizationID
        case nil: return nil
        }
    }

    private var canDelete: Bool {
        switch selection {
        case .organization(let id): return model.workspace.organization(id)?.isPersonal == false
        case .project: return true
        case nil: return false
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .organization(let id):
            if let organization = model.workspace.organization(id) {
                Form {
                    TextField("Name", text: organizationBinding(id, \.name))
                    Text("Brief the watch model reads when it reviews messages mapped here")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: organizationBinding(id, \.brief))
                        .frame(minHeight: 140)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                    if organization.isPersonal {
                        Text("Personal holds personal development and life. It can be renamed but not removed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
        case .project(let id):
            if let project = model.workspace.project(id) {
                Form {
                    Picker("Organization", selection: projectOrganizationBinding(id)) {
                        ForEach(model.workspace.organizations.sorted { $0.sortOrder < $1.sortOrder }) { organization in
                            Text(organization.name).tag(organization.id)
                        }
                    }
                    TextField("Name", text: projectBinding(id, \.name))
                    TextField("Outcome", text: projectBinding(id, \.outcome))
                    Toggle("Target date", isOn: targetDateEnabled(id))
                    if project.targetDate != nil {
                        DatePicker("Date", selection: targetDateBinding(id), displayedComponents: .date)
                    }
                    Text("Project brief")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: projectBinding(id, \.brief))
                        .frame(minHeight: 140)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                }
                .padding()
            }
        case nil:
            Text("Select an organization or project")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func organizationBinding(_ id: UUID, _ keyPath: WritableKeyPath<Organization, String>) -> Binding<String> {
        Binding(
            get: { model.workspace.organization(id)?[keyPath: keyPath] ?? "" },
            set: { value in
                guard var organization = model.workspace.organization(id) else { return }
                organization[keyPath: keyPath] = value
                model.attempt { try model.store.save(organization) }
            }
        )
    }

    private func projectBinding(_ id: UUID, _ keyPath: WritableKeyPath<Project, String>) -> Binding<String> {
        Binding(
            get: { model.workspace.project(id)?[keyPath: keyPath] ?? "" },
            set: { value in
                guard var project = model.workspace.project(id) else { return }
                project[keyPath: keyPath] = value
                model.attempt { try model.store.save(project) }
            }
        )
    }

    private func targetDateEnabled(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { model.workspace.project(id)?.targetDate != nil },
            set: { enabled in
                guard var project = model.workspace.project(id) else { return }
                project.targetDate = enabled ? Date().addingTimeInterval(86_400 * 30) : nil
                model.attempt { try model.store.save(project) }
            }
        )
    }

    private func targetDateBinding(_ id: UUID) -> Binding<Date> {
        Binding(
            get: { model.workspace.project(id)?.targetDate ?? Date() },
            set: { value in
                guard var project = model.workspace.project(id) else { return }
                project.targetDate = value
                model.attempt { try model.store.save(project) }
            }
        )
    }

    private func projectOrganizationBinding(_ id: UUID) -> Binding<UUID> {
        Binding(
            get: { model.workspace.project(id)?.organizationID ?? Organization.personalID },
            set: { value in model.attempt { try model.moveProject(id, to: value) } }
        )
    }

    private func deleteSelection() {
        switch selection {
        case .organization(let id):
            model.attempt { try model.store.deleteOrganization(id: id) }
        case .project(let id):
            model.attempt { try model.store.deleteProject(id: id) }
        case nil:
            return
        }
        selection = nil
    }
}

/** Working hours, recall behavior, and scheduling defaults. */
struct GeneralSettingsView: View {
    @Bindable var model: AppModel

    private let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    var body: some View {
        Form {
            Section("Working hours") {
                ForEach(1...7, id: \.self) { weekday in
                    HStack {
                        Toggle(weekdayNames[weekday - 1], isOn: dayEnabled(weekday))
                            .frame(width: 140, alignment: .leading)
                        TextField("Start", text: dayTime(weekday, start: true))
                            .frame(width: 70)
                        Text("to")
                        TextField("End", text: dayTime(weekday, start: false))
                            .frame(width: 70)
                    }
                }
            }
            Section("Recall and planning") {
                Stepper("Deadline window: \(model.workspace.settings.deadlineWindowDays) days", value: settingBinding(\.deadlineWindowDays), in: 0...14)
                Stepper("Default recall hour: \(model.workspace.settings.defaultRecallHour):00", value: settingBinding(\.defaultRecallHour), in: 0...23)
                Stepper("Planning horizon: \(model.workspace.settings.horizonDays) days", value: settingBinding(\.horizonDays), in: 1...28)
                Picker("Plan mode", selection: settingBinding(\.scheduleMode)) {
                    ForEach(ScheduleMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func settingBinding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.workspace.settings[keyPath: keyPath] },
            set: { value in model.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }

    private func dayEnabled(_ weekday: Int) -> Binding<Bool> {
        Binding(
            get: { model.workspace.settings.workingHours.days.first { $0.weekday == weekday }?.enabled ?? false },
            set: { value in
                model.updateSettings { settings in
                    if let index = settings.workingHours.days.firstIndex(where: { $0.weekday == weekday }) {
                        settings.workingHours.days[index].enabled = value
                    }
                }
            }
        )
    }

    private func dayTime(_ weekday: Int, start: Bool) -> Binding<String> {
        Binding(
            get: {
                guard let day = model.workspace.settings.workingHours.days.first(where: { $0.weekday == weekday }) else { return "" }
                return Formatters.minuteOfDay(start ? day.startMinute : day.endMinute)
            },
            set: { text in
                guard let minute = Formatters.parseMinuteOfDay(text) else { return }
                model.updateSettings { settings in
                    if let index = settings.workingHours.days.firstIndex(where: { $0.weekday == weekday }) {
                        if start {
                            settings.workingHours.days[index].startMinute = minute
                        } else {
                            settings.workingHours.days[index].endMinute = minute
                        }
                    }
                }
            }
        )
    }
}
