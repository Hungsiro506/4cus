import SwiftUI

/** Connected calendar accounts, their calendars, and the client IDs needed to sign in. */
struct CalendarsSettingsView: View {
    @Bindable var model: AppModel
    @State private var googleSecret = ""
    @State private var includeTeams = false

    private var service: CalendarService { model.calendarService }

    var body: some View {
        Form {
            Section("Sign-in clients") {
                TextField("Google client ID", text: settingBinding(\.googleClientID))
                SecureField("Google client secret (if your client has one)", text: $googleSecret)
                    .onSubmit(saveGoogleSecret)
                TextField("Microsoft client ID", text: settingBinding(\.microsoftClientID))
                TextField("Microsoft tenant", text: settingBinding(\.microsoftTenant))
                Text("Google: create a Desktop OAuth client with the Calendar API enabled. Microsoft: register a Mobile and desktop app with redirect http://localhost and the Calendars.Read permission.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Accounts") {
                if model.workspace.calendarAccounts.isEmpty {
                    Text("No accounts connected").foregroundStyle(.secondary)
                }
                ForEach(model.workspace.calendarAccounts) { account in
                    accountBlock(account)
                }
                HStack {
                    Button("Connect Google") {
                        saveGoogleSecret()
                        Task { await service.connect(vendor: .google, includeTeams: false) }
                    }
                    Button("Connect Microsoft") {
                        Task { await service.connect(vendor: .microsoft, includeTeams: includeTeams) }
                    }
                    Toggle("Also allow reading Teams chats", isOn: $includeTeams)
                    Spacer()
                    Button("Refresh now") {
                        Task { await service.refreshAll(updateCalendarList: true) }
                    }
                }
                .disabled(service.connecting)
                if let status = service.status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Refresh") {
                Stepper("Every \(model.workspace.settings.calendarRefreshMinutes) minutes", value: settingBinding(\.calendarRefreshMinutes), in: 5...120, step: 5)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            googleSecret = model.secrets.get(SecretName.googleClientSecret) ?? ""
        }
    }

    private func accountBlock(_ account: CalendarAccount) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(account.vendor.label)  \(account.email)").font(.headline)
                if account.capabilities.contains(.teams) {
                    Text("Teams").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") {
                    Task { await service.refresh(accountID: account.id, updateCalendarList: true) }
                }
                Button("Disconnect", role: .destructive) { service.disconnect(accountID: account.id) }
            }
            ForEach(model.workspace.calendarSources.filter { $0.accountID == account.id }) { source in
                HStack {
                    Toggle(source.name, isOn: Binding(
                        get: { source.enabled },
                        set: { service.setSource(source, enabled: $0) }
                    ))
                    Spacer()
                    if let refreshed = source.lastRefreshedAt {
                        Text("read " + Formatters.dayAndClock(refreshed, calendar: model.calendar))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func saveGoogleSecret() {
        if googleSecret.isBlank {
            model.secrets.remove(SecretName.googleClientSecret)
        } else {
            model.attempt { try model.secrets.set(googleSecret.trimmed, for: SecretName.googleClientSecret) }
        }
    }

    private func settingBinding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.workspace.settings[keyPath: keyPath] },
            set: { value in model.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }
}
