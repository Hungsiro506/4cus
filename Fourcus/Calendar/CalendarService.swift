import AppKit
import Foundation
import Observation

/** Connects Google and Microsoft accounts and keeps a read-only cache of busy time. */
@MainActor
@Observable
final class CalendarService {
    var status: String?
    var connecting = false
    var refreshing = false

    @ObservationIgnored private let store: WorkStore
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let transport: HTTPTransport
    @ObservationIgnored private let settings: () -> AppSettings
    @ObservationIgnored private let openURL: @Sendable (URL) -> Void
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var tokens: [UUID: TokenSet] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(
        store: WorkStore,
        secrets: SecretStore,
        settings: @escaping () -> AppSettings,
        transport: HTTPTransport = URLSessionTransport(),
        openURL: @escaping @Sendable (URL) -> Void = { NSWorkspace.shared.open($0) },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.secrets = secrets
        self.settings = settings
        self.transport = transport
        self.openURL = openURL
        self.clock = clock
    }

    /** The provider settings for a vendor, read from settings and the Keychain. */
    func config(for vendor: CalendarVendor, includeTeams: Bool) throws -> OAuthProviderConfig {
        let current = settings()
        switch vendor {
        case .google:
            return try .google(clientID: current.googleClientID, clientSecret: secrets.get(SecretName.googleClientSecret))
        case .microsoft:
            return try .microsoft(clientID: current.microsoftClientID, tenant: current.microsoftTenant, includeTeams: includeTeams)
        }
    }

    private func api(for vendor: CalendarVendor) -> CalendarProviderAPI {
        switch vendor {
        case .google: return GoogleCalendarAPI(transport: transport)
        case .microsoft: return MicrosoftCalendarAPI(transport: transport)
        }
    }

    /** Signs in through the browser and stores the account with its calendars. */
    func connect(vendor: CalendarVendor, includeTeams: Bool) async {
        guard !connecting else { return }
        connecting = true
        defer { connecting = false }
        do {
            let config = try config(for: vendor, includeTeams: includeTeams)
            status = "Waiting for \(vendor.label) sign-in in your browser"
            let tokens = try await OAuthFlow.authorize(config: config, client: OAuthClient(transport: transport), openURL: openURL, now: clock)
            try await register(tokens: tokens, vendor: vendor, includeTeams: includeTeams)
        } catch {
            status = error.localizedDescription
        }
    }

    /** Stores the account that tokens belong to. Signing in again to the same email reuses the account. */
    func register(tokens: TokenSet, vendor: CalendarVendor, includeTeams: Bool) async throws {
        guard let refreshToken = tokens.refreshToken else {
            throw CalendarError.malformed("the provider did not return a refresh token")
        }
        let email = JWT.email(from: tokens.idToken) ?? "\(vendor.label) account"
        let existing = try store.loadWorkspace().calendarAccounts.first { $0.vendor == vendor && $0.email.lowercased() == email.lowercased() }
        let capabilities: [AccountCapability] = includeTeams ? [.calendar, .teams] : [.calendar]
        let account = CalendarAccount(
            id: existing?.id ?? UUID(),
            vendor: vendor,
            label: existing?.label ?? email,
            email: email,
            capabilities: capabilities,
            createdAt: existing?.createdAt ?? clock()
        )

        let remote = try await api(for: vendor).calendars(accessToken: tokens.accessToken)
        let sources = remote.map { CalendarSource(accountID: account.id, remoteID: $0.id, name: $0.name, enabled: $0.primary) }
        try store.save(account: account, sources: sources)
        try secrets.set(refreshToken, for: SecretName.refreshToken(accountID: account.id))
        self.tokens[account.id] = tokens
        status = "Connected \(email)"
        await refresh(accountID: account.id)
    }

    /** Removes the account, its calendars, cached busy time, and its refresh token. */
    func disconnect(accountID: UUID) {
        secrets.remove(SecretName.refreshToken(accountID: accountID))
        tokens[accountID] = nil
        do {
            try store.deleteAccount(id: accountID)
            status = "Disconnected"
        } catch {
            status = error.localizedDescription
        }
    }

    /** Turns a calendar on or off as a source of busy time. */
    func setSource(_ source: CalendarSource, enabled: Bool) {
        do {
            try store.setSource(id: source.id, enabled: enabled)
        } catch {
            status = error.localizedDescription
            return
        }
        if enabled {
            Task { await refresh(accountID: source.accountID) }
        }
    }

    /** A usable access token for the account, refreshed when needed. Also used by the Teams connector. */
    func accessToken(for account: CalendarAccount) async throws -> String {
        let now = clock()
        if let cached = tokens[account.id], cached.isFresh(at: now) {
            return cached.accessToken
        }
        guard let refreshToken = secrets.get(SecretName.refreshToken(accountID: account.id)) else {
            throw CalendarError.reauthorizationNeeded(account.label)
        }
        let config = try config(for: account.vendor, includeTeams: account.capabilities.contains(.teams))
        do {
            let fresh = try await OAuthClient(transport: transport).refresh(refreshToken: refreshToken, config: config, now: now)
            if let rotated = fresh.refreshToken, rotated != refreshToken {
                try secrets.set(rotated, for: SecretName.refreshToken(accountID: account.id))
            }
            tokens[account.id] = fresh
            return fresh.accessToken
        } catch CalendarError.reauthorizationNeeded {
            throw CalendarError.reauthorizationNeeded(account.label)
        }
    }

    /** Refreshes every connected account. */
    func refreshAll(updateCalendarList: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let accounts = (try? store.loadWorkspace().calendarAccounts) ?? []
        for account in accounts {
            await refresh(accountID: account.id, updateCalendarList: updateCalendarList)
        }
    }

    /** Re-reads the busy time of the account's enabled calendars. One failing calendar does not stop the rest. */
    func refresh(accountID: UUID, updateCalendarList: Bool = false) async {
        guard
            let workspace = try? store.loadWorkspace(),
            let account = workspace.calendarAccounts.first(where: { $0.id == accountID })
        else { return }

        do {
            let token = try await accessToken(for: account)
            let provider = api(for: account.vendor)

            if updateCalendarList {
                let remote = try await provider.calendars(accessToken: token)
                let sources = remote.map { CalendarSource(accountID: account.id, remoteID: $0.id, name: $0.name, enabled: false) }
                try store.save(account: account, sources: sources)
            }

            let now = clock()
            let calendar = Calendar.current
            let horizon = max(settings().horizonDays, 1) + 7
            let start = calendar.startOfDay(for: now)
            let end = calendar.date(byAdding: .day, value: horizon, to: start) ?? start
            let window = TimeBlock(start: start, end: end)

            let sources = try store.loadWorkspace().calendarSources.filter { $0.accountID == account.id && $0.enabled }
            var failures: [String] = []
            for source in sources {
                do {
                    let blocks = try await provider.busy(accessToken: token, calendarID: source.remoteID, window: window)
                    let intervals = blocks.map { BusyInterval(sourceID: source.id, start: $0.start, end: $0.end) }
                    try store.replaceBusy(sourceID: source.id, intervals: intervals, refreshedAt: now)
                } catch {
                    failures.append("\(source.name): \(error.localizedDescription)")
                }
            }
            status = failures.isEmpty ? "Calendars refreshed" : failures.joined(separator: "; ")
        } catch {
            status = "\(account.label): \(error.localizedDescription)"
        }
    }

    /** Refreshes on a timer until stopped. */
    func startAutoRefresh() {
        loop?.cancel()
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshAll()
                let minutes = max(self.settings().calendarRefreshMinutes, 1)
                try? await Task.sleep(for: .seconds(minutes * 60))
            }
        }
    }

    /** Stops the timer. */
    func stopAutoRefresh() {
        loop?.cancel()
        loop = nil
    }
}
