import XCTest
@testable import Fourcus

final class CalendarParsingTests: XCTestCase {
    func testParsesDateVariants() {
        let expected = TestClock.date(2026, 11, 30, 9, 30)
        XCTAssertEqual(CalendarParsing.parseDate("2026-11-30T09:30:00Z"), expected)
        XCTAssertEqual(CalendarParsing.parseDate("2026-11-30T09:30:00.000Z"), expected)
        XCTAssertEqual(CalendarParsing.parseDate("2026-11-30T09:30:00.0000000"), expected)
        XCTAssertEqual(CalendarParsing.parseDate("2026-11-30T16:30:00+07:00"), expected)
        XCTAssertNil(CalendarParsing.parseDate("tomorrow"))
    }

    func testGoogleCalendarList() throws {
        let json = """
        {"items":[{"id":"me@acme.test","summary":"me@acme.test","primary":true},{"id":"team","summary":"Team","summaryOverride":"Team calendar"},{"summary":"no id"}],"nextPageToken":"p2"}
        """
        let page = try CalendarParsing.googleCalendars(Data(json.utf8))
        XCTAssertEqual(page.calendars, [RemoteCalendar(id: "me@acme.test", name: "me@acme.test", primary: true), RemoteCalendar(id: "team", name: "Team calendar", primary: false)])
        XCTAssertEqual(page.next, "p2")
    }

    func testGoogleFreeBusy() throws {
        let json = """
        {"calendars":{"primary":{"busy":[{"start":"2026-11-30T02:00:00Z","end":"2026-11-30T03:00:00Z"},{"start":"2026-11-30T05:00:00Z","end":"2026-11-30T05:00:00Z"}]}}}
        """
        let blocks = try CalendarParsing.googleBusy(Data(json.utf8), calendarID: "primary")
        XCTAssertEqual(blocks, [TimeBlock(start: TestClock.date(2026, 11, 30, 2), end: TestClock.date(2026, 11, 30, 3))])
    }

    func testGoogleFreeBusyReportsPerCalendarErrors() {
        let json = #"{"calendars":{"x":{"errors":[{"domain":"global","reason":"notFound"}],"busy":[]}}}"#
        XCTAssertThrowsError(try CalendarParsing.googleBusy(Data(json.utf8), calendarID: "x")) { error in
            XCTAssertEqual(error as? CalendarError, .remote("Calendar could not be read: notFound"))
        }
    }

    func testGoogleApiErrorEnvelope() {
        let json = #"{"error":{"code":403,"message":"Calendar API has not been used"}}"#
        XCTAssertThrowsError(try CalendarParsing.googleCalendars(Data(json.utf8)))
        XCTAssertThrowsError(try CalendarParsing.googleBusy(Data("[]".utf8), calendarID: "x"))
    }

    func testMicrosoftCalendars() throws {
        let json = #"{"value":[{"id":"AAA=","name":"Calendar","isDefaultCalendar":true},{"id":"BBB=","name":"Birthdays"}],"@odata.nextLink":"https://graph.microsoft.com/next"}"#
        let page = try CalendarParsing.microsoftCalendars(Data(json.utf8))
        XCTAssertEqual(page.calendars.map(\.name), ["Calendar", "Birthdays"])
        XCTAssertEqual(page.calendars.map(\.primary), [true, false])
        XCTAssertEqual(page.next, "https://graph.microsoft.com/next")
    }

    func testMicrosoftBusyKeepsOnlyBusyStatesAndSkipsCancelled() throws {
        let json = """
        {"value":[
         {"showAs":"busy","isCancelled":false,"start":{"dateTime":"2026-11-30T09:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-30T10:00:00.0000000","timeZone":"UTC"}},
         {"showAs":"free","start":{"dateTime":"2026-11-30T10:00:00.0000000"},"end":{"dateTime":"2026-11-30T11:00:00.0000000"}},
         {"showAs":"tentative","start":{"dateTime":"2026-11-30T11:00:00.0000000"},"end":{"dateTime":"2026-11-30T12:00:00.0000000"}},
         {"showAs":"oof","start":{"dateTime":"2026-11-30T13:00:00.0000000"},"end":{"dateTime":"2026-11-30T14:00:00.0000000"}},
         {"showAs":"busy","isCancelled":true,"start":{"dateTime":"2026-11-30T15:00:00.0000000"},"end":{"dateTime":"2026-11-30T16:00:00.0000000"}},
         {"showAs":"workingElsewhere","start":{"dateTime":"2026-11-30T16:00:00.0000000"},"end":{"dateTime":"2026-11-30T17:00:00.0000000"}}
        ],"@odata.nextLink":"https://graph.microsoft.com/page2"}
        """
        let page = try CalendarParsing.microsoftBusy(Data(json.utf8))
        XCTAssertEqual(page.blocks.map(\.start), [TestClock.date(2026, 11, 30, 9), TestClock.date(2026, 11, 30, 11), TestClock.date(2026, 11, 30, 13)])
        XCTAssertEqual(page.next, "https://graph.microsoft.com/page2")
    }

    func testEventTitlesAreNeverRead() throws {
        let json = #"{"value":[{"subject":"Secret merger","showAs":"busy","start":{"dateTime":"2026-11-30T09:00:00"},"end":{"dateTime":"2026-11-30T10:00:00"}}]}"#
        let page = try CalendarParsing.microsoftBusy(Data(json.utf8))
        XCTAssertEqual(page.blocks.count, 1)
        XCTAssertFalse(String(describing: page).contains("Secret"))
    }
}

final class OAuthTests: XCTestCase {
    func testPKCEMatchesRFCVector() {
        XCTAssertEqual(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testGeneratedVerifierIsUrlSafeAndLongEnough() {
        let pkce = PKCE.make()
        XCTAssertGreaterThanOrEqual(pkce.verifier.count, 43)
        XCTAssertNil(pkce.verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
        XCTAssertEqual(PKCE.challenge(for: pkce.verifier), pkce.challenge)
        XCTAssertNotEqual(PKCE.make().verifier, pkce.verifier)
    }

    func testProvidersRequireAClientID() {
        XCTAssertThrowsError(try OAuthProviderConfig.google(clientID: " ", clientSecret: nil))
        XCTAssertThrowsError(try OAuthProviderConfig.microsoft(clientID: "", tenant: "common", includeTeams: false))
    }

    func testGoogleAuthorizationURL() throws {
        let config = try OAuthProviderConfig.google(clientID: "client", clientSecret: nil)
        let url = config.authorizationURL(redirect: "http://127.0.0.1:5555", challenge: "chal", state: "st")
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["client_id"], "client")
        XCTAssertEqual(items["redirect_uri"], "http://127.0.0.1:5555")
        XCTAssertEqual(items["code_challenge"], "chal")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["state"], "st")
        XCTAssertEqual(items["access_type"], "offline")
        XCTAssertEqual(items["scope"], "openid email https://www.googleapis.com/auth/calendar.readonly")
    }

    func testMicrosoftScopesGrowWithTeams() throws {
        let calendarOnly = try OAuthProviderConfig.microsoft(clientID: "c", tenant: "", includeTeams: false)
        XCTAssertTrue(calendarOnly.scopes.contains("Calendars.Read"))
        XCTAssertFalse(calendarOnly.scopes.contains("Chat.Read"))
        XCTAssertTrue(calendarOnly.authorizeURL.absoluteString.contains("/common/"))
        let withTeams = try OAuthProviderConfig.microsoft(clientID: "c", tenant: "contoso", includeTeams: true)
        XCTAssertTrue(withTeams.scopes.contains("Chat.Read"))
        XCTAssertTrue(withTeams.authorizeURL.absoluteString.contains("/contoso/"))
        XCTAssertEqual(withTeams.redirectHost, "localhost")
    }

    func testTokenParsing() throws {
        let now = TestClock.monday
        let ok = try OAuthTokens.parse(Data(#"{"access_token":"a","refresh_token":"r","expires_in":3600,"id_token":"x.y.z"}"#.utf8), now: now)
        XCTAssertEqual(ok.accessToken, "a")
        XCTAssertEqual(ok.refreshToken, "r")
        XCTAssertEqual(ok.expiresAt, now.addingTimeInterval(3600))
        XCTAssertTrue(ok.isFresh(at: now))
        XCTAssertFalse(ok.isFresh(at: now.addingTimeInterval(3560)))
    }

    func testInvalidGrantMeansReauthorize() {
        let data = Data(#"{"error":"invalid_grant","error_description":"expired"}"#.utf8)
        XCTAssertThrowsError(try OAuthTokens.parse(data, now: TestClock.monday)) { error in
            XCTAssertEqual(error as? CalendarError, .reauthorizationNeeded("expired"))
        }
    }

    func testEmailComesFromIdToken() {
        func jwt(_ claims: String) -> String {
            let payload = PKCE.base64URL(Data(claims.utf8))
            return "header.\(payload).signature"
        }
        XCTAssertEqual(JWT.email(from: jwt(#"{"email":"me@acme.test"}"#)), "me@acme.test")
        XCTAssertEqual(JWT.email(from: jwt(#"{"preferred_username":"me@corp.test"}"#)), "me@corp.test")
        XCTAssertNil(JWT.email(from: "garbage"))
        XCTAssertNil(JWT.email(from: nil))
    }

    func testLoopbackRequestParsing() {
        let request = "GET /?code=abc%20d&state=xyz HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        XCTAssertEqual(LoopbackReceiver.parameters(fromRequest: request), ["code": "abc d", "state": "xyz"])
        XCTAssertEqual(LoopbackReceiver.parameters(fromRequest: "GET /favicon.ico HTTP/1.1\r\n\r\n"), [:])
        XCTAssertEqual(LoopbackReceiver.parameters(fromRequest: "GET /?error=access_denied HTTP/1.1\r\n\r\n"), ["error": "access_denied"])
    }

    func testLoopbackReceiverDeliversTheRedirect() async throws {
        let receiver = try LoopbackReceiver()
        defer { receiver.stop() }
        let port = try await receiver.start()
        async let parameters = receiver.waitForCallback(timeout: .seconds(5))
        let url = URL(string: "http://127.0.0.1:\(port)/?code=c1&state=s1")!
        let (_, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let received = try await parameters
        XCTAssertEqual(received, ["code": "c1", "state": "s1"])
    }
}

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    struct Route {
        var match: (URLRequest) -> Bool
        var respond: (URLRequest) -> (Data, Int)
    }

    private let lock = NSLock()
    private var routes: [Route] = []
    private var recorded: [URLRequest] = []

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func on(_ fragment: String, status: Int = 200, body: @escaping (URLRequest) -> String) {
        lock.lock()
        routes.append(Route(match: { $0.url?.absoluteString.contains(fragment) == true }, respond: { (Data(body($0).utf8), status) }))
        lock.unlock()
    }

    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        lock.lock()
        recorded.append(request)
        let route = routes.last { $0.match(request) }
        lock.unlock()
        guard let route else { return (Data("{}".utf8), 404) }
        let (data, status) = route.respond(request)
        return (data: data, status: status)
    }
}

final class ProviderAPITests: XCTestCase {
    func testGoogleBusyRequestShapeAndParsing() async throws {
        let transport = FakeTransport()
        transport.on("/freeBusy") { _ in #"{"calendars":{"primary":{"busy":[{"start":"2026-11-30T02:00:00Z","end":"2026-11-30T03:00:00Z"}]}}}"# }
        let api = GoogleCalendarAPI(transport: transport)
        let window = TimeBlock(start: TestClock.date(2026, 11, 30), end: TestClock.date(2026, 12, 7))
        let blocks = try await api.busy(accessToken: "tok", calendarID: "primary", window: window)
        XCTAssertEqual(blocks.count, 1)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["timeMin"] as? String, "2026-11-30T00:00:00Z")
        XCTAssertEqual(body["timeMax"] as? String, "2026-12-07T00:00:00Z")
    }

    func testGoogleCalendarListFollowsPages() async throws {
        let transport = FakeTransport()
        transport.on("calendarList") { request in
            request.url?.absoluteString.contains("pageToken=p2") == true
                ? #"{"items":[{"id":"b","summary":"B"}]}"#
                : #"{"items":[{"id":"a","summary":"A","primary":true}],"nextPageToken":"p2"}"#
        }
        let calendars = try await GoogleCalendarAPI(transport: transport).calendars(accessToken: "t")
        XCTAssertEqual(calendars.map(\.id), ["a", "b"])
    }

    func testMicrosoftBusyFollowsNextLinkAndAsksForUTC() async throws {
        let transport = FakeTransport()
        transport.on("calendarView") { request in
            request.url?.absoluteString.contains("page2") == true
                ? #"{"value":[{"showAs":"busy","start":{"dateTime":"2026-11-30T11:00:00"},"end":{"dateTime":"2026-11-30T12:00:00"}}]}"#
                : #"{"value":[{"showAs":"busy","start":{"dateTime":"2026-11-30T09:00:00"},"end":{"dateTime":"2026-11-30T10:00:00"}}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/calendars/x/calendarView?page2"}"#
        }
        let api = MicrosoftCalendarAPI(transport: transport)
        let blocks = try await api.busy(accessToken: "t", calendarID: "AAA=/x", window: TimeBlock(start: TestClock.date(2026, 11, 30), end: TestClock.date(2026, 12, 7)))
        XCTAssertEqual(blocks.count, 2)
        let first = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(first.value(forHTTPHeaderField: "Prefer"), "outlook.timezone=\"UTC\"")
        XCTAssertTrue(first.url?.absoluteString.contains("AAA%3D%2Fx") == true)
    }

    func testUnauthorizedMeansReauthorize() async {
        let transport = FakeTransport()
        transport.on("calendarList", status: 401) { _ in "{}" }
        do {
            _ = try await GoogleCalendarAPI(transport: transport).calendars(accessToken: "t")
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? CalendarError, .reauthorizationNeeded("this account"))
        }
    }
}

@MainActor
final class CalendarServiceTests: XCTestCase {
    private func idToken(_ email: String) -> String {
        "h.\(PKCE.base64URL(Data(#"{"email":"\#(email)"}"#.utf8))).s"
    }

    private func makeService(transport: FakeTransport, secrets: SecretStore = InMemorySecretStore(), store: WorkStore? = nil, clock: @escaping @Sendable () -> Date = { TestClock.monday }) throws -> (CalendarService, WorkStore, SecretStore) {
        let store = try store ?? Fixtures.seededStore()
        var settings = AppSettings()
        settings.googleClientID = "g-client"
        settings.microsoftClientID = "m-client"
        let service = CalendarService(store: store, secrets: secrets, settings: { settings }, transport: transport, openURL: { _ in }, clock: clock)
        return (service, store, secrets)
    }

    private func googleTransport() -> FakeTransport {
        let transport = FakeTransport()
        transport.on("calendarList") { _ in #"{"items":[{"id":"primary","summary":"Main","primary":true},{"id":"side","summary":"Side"}]}"# }
        transport.on("/freeBusy") { _ in #"{"calendars":{"primary":{"busy":[{"start":"2026-11-30T09:00:00Z","end":"2026-11-30T10:00:00Z"}]}}}"# }
        return transport
    }

    func testRegisteringAnAccountStoresCalendarsAndCachesOnlyEnabledOnes() async throws {
        let transport = googleTransport()
        let (service, store, secrets) = try makeService(transport: transport)
        let tokens = TokenSet(accessToken: "a", refreshToken: "r", expiresAt: TestClock.monday.addingTimeInterval(3600), idToken: idToken("me@acme.test"))
        try await service.register(tokens: tokens, vendor: .google, includeTeams: false)

        let workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.calendarAccounts.map(\.email), ["me@acme.test"])
        XCTAssertEqual(workspace.calendarSources.map(\.name).sorted(), ["Main", "Side"])
        XCTAssertEqual(workspace.calendarSources.first { $0.name == "Main" }?.enabled, true)
        XCTAssertEqual(workspace.calendarSources.first { $0.name == "Side" }?.enabled, false)
        XCTAssertEqual(workspace.busyIntervals.count, 1)
        XCTAssertEqual(workspace.enabledBusyBlocks(), [TimeBlock(start: TestClock.date(2026, 11, 30, 9), end: TestClock.date(2026, 11, 30, 10))])
        let account = try XCTUnwrap(workspace.calendarAccounts.first)
        XCTAssertEqual(secrets.get(SecretName.refreshToken(accountID: account.id)), "r")
        XCTAssertEqual(transport.requests.filter { $0.url?.absoluteString.contains("/freeBusy") == true }.count, 1)
    }

    func testSigningInAgainToTheSameEmailReusesTheAccountAndKeepsToggles() async throws {
        let transport = googleTransport()
        let (service, store, _) = try makeService(transport: transport)
        let tokens = TokenSet(accessToken: "a", refreshToken: "r", expiresAt: TestClock.monday.addingTimeInterval(3600), idToken: idToken("me@acme.test"))
        try await service.register(tokens: tokens, vendor: .google, includeTeams: false)
        let side = try XCTUnwrap(try store.loadWorkspace().calendarSources.first { $0.name == "Side" })
        try store.setSource(id: side.id, enabled: true)
        try await service.register(tokens: tokens, vendor: .google, includeTeams: false)

        let workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.calendarAccounts.count, 1)
        XCTAssertEqual(workspace.calendarSources.count, 2)
        XCTAssertEqual(workspace.calendarSources.first { $0.name == "Side" }?.enabled, true)
    }

    func testMultipleAccountsAreKeptSeparate() async throws {
        let transport = googleTransport()
        transport.on("graph.microsoft.com/v1.0/me/calendars?") { _ in #"{"value":[{"id":"cal","name":"Calendar","isDefaultCalendar":true}]}"# }
        transport.on("calendarView") { _ in #"{"value":[{"showAs":"busy","start":{"dateTime":"2026-11-30T13:00:00"},"end":{"dateTime":"2026-11-30T14:00:00"}}]}"# }
        let (service, store, _) = try makeService(transport: transport)
        try await service.register(tokens: TokenSet(accessToken: "a", refreshToken: "r", expiresAt: TestClock.monday.addingTimeInterval(3600), idToken: idToken("me@acme.test")), vendor: .google, includeTeams: false)
        try await service.register(tokens: TokenSet(accessToken: "b", refreshToken: "r2", expiresAt: TestClock.monday.addingTimeInterval(3600), idToken: idToken("me@corp.test")), vendor: .microsoft, includeTeams: true)

        let workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.calendarAccounts.count, 2)
        XCTAssertEqual(workspace.enabledBusyBlocks().count, 2)
        XCTAssertEqual(workspace.calendarAccounts.first { $0.vendor == .microsoft }?.capabilities, [.calendar, .teams])
    }

    func testDisablingACalendarRemovesItFromBusyTime() async throws {
        let (service, store, _) = try makeService(transport: googleTransport())
        try await service.register(tokens: TokenSet(accessToken: "a", refreshToken: "r", expiresAt: TestClock.monday.addingTimeInterval(3600), idToken: idToken("me@acme.test")), vendor: .google, includeTeams: false)
        let main = try XCTUnwrap(try store.loadWorkspace().calendarSources.first { $0.name == "Main" })
        try store.setSource(id: main.id, enabled: false)
        XCTAssertTrue(try store.loadWorkspace().enabledBusyBlocks().isEmpty)
    }

    func testExpiredAccessTokenIsRefreshedAndRotatedRefreshTokenIsStored() async throws {
        let transport = googleTransport()
        transport.on("oauth2.googleapis.com/token") { _ in #"{"access_token":"new","refresh_token":"r-rotated","expires_in":3600}"# }
        let clockBox = ClockBox(TestClock.monday)
        let (service, store, secrets) = try makeService(transport: transport, clock: { clockBox.now })
        try await service.register(tokens: TokenSet(accessToken: "old", refreshToken: "r", expiresAt: TestClock.monday.addingTimeInterval(600), idToken: idToken("me@acme.test")), vendor: .google, includeTeams: false)
        let account = try XCTUnwrap(try store.loadWorkspace().calendarAccounts.first)

        clockBox.now = TestClock.monday.addingTimeInterval(7200)
        let token = try await service.accessToken(for: account)
        XCTAssertEqual(token, "new")
        XCTAssertEqual(secrets.get(SecretName.refreshToken(accountID: account.id)), "r-rotated")
        let tokenRequest = try XCTUnwrap(transport.requests.last { $0.url?.absoluteString.contains("oauth2.googleapis.com") == true })
        let body = String(data: try XCTUnwrap(tokenRequest.httpBody), encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("grant_type=refresh_token"))
        XCTAssertTrue(body.contains("refresh_token=r"))
        XCTAssertFalse(body.contains("client_secret"))
    }

    func testRevokedRefreshTokenAsksForSignIn() async throws {
        let transport = googleTransport()
        transport.on("oauth2.googleapis.com/token") { _ in #"{"error":"invalid_grant","error_description":"revoked"}"# }
        let clockBox = ClockBox(TestClock.monday)
        let (service, store, _) = try makeService(transport: transport, clock: { clockBox.now })
        try await service.register(tokens: TokenSet(accessToken: "old", refreshToken: "r", expiresAt: TestClock.monday.addingTimeInterval(600), idToken: idToken("me@acme.test")), vendor: .google, includeTeams: false)
        let account = try XCTUnwrap(try store.loadWorkspace().calendarAccounts.first)

        clockBox.now = TestClock.monday.addingTimeInterval(7200)
        await service.refresh(accountID: account.id)
        XCTAssertEqual(service.status, "me@acme.test: Sign in again to me@acme.test")
        XCTAssertEqual(try store.loadWorkspace().busyIntervals.count, 1)
    }

    func testOneFailingCalendarDoesNotStopTheOthers() async throws {
        let transport = FakeTransport()
        transport.on("calendarList") { _ in #"{"items":[{"id":"primary","summary":"Main","primary":true},{"id":"bad","summary":"Bad","primary":true}]}"# }
        transport.on("/freeBusy") { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            return body.contains("\"bad\"")
                ? #"{"calendars":{"bad":{"errors":[{"reason":"notFound"}],"busy":[]}}}"#
                : #"{"calendars":{"primary":{"busy":[{"start":"2026-11-30T09:00:00Z","end":"2026-11-30T10:00:00Z"}]}}}"#
        }
        let (service, store, _) = try makeService(transport: transport)
        try await service.register(tokens: TokenSet(accessToken: "a", refreshToken: "r", expiresAt: TestClock.monday.addingTimeInterval(3600), idToken: idToken("me@acme.test")), vendor: .google, includeTeams: false)
        XCTAssertEqual(try store.loadWorkspace().busyIntervals.count, 1)
        XCTAssertTrue(service.status?.contains("Bad") == true)
    }

    func testDisconnectRemovesEverythingForTheAccount() async throws {
        let (service, store, secrets) = try makeService(transport: googleTransport())
        try await service.register(tokens: TokenSet(accessToken: "a", refreshToken: "r", expiresAt: TestClock.monday.addingTimeInterval(3600), idToken: idToken("me@acme.test")), vendor: .google, includeTeams: false)
        let account = try XCTUnwrap(try store.loadWorkspace().calendarAccounts.first)
        service.disconnect(accountID: account.id)
        let workspace = try store.loadWorkspace()
        XCTAssertTrue(workspace.calendarAccounts.isEmpty)
        XCTAssertTrue(workspace.calendarSources.isEmpty)
        XCTAssertTrue(workspace.busyIntervals.isEmpty)
        XCTAssertNil(secrets.get(SecretName.refreshToken(accountID: account.id)))
    }

    func testMissingRefreshTokenIsRejected() async throws {
        let (service, _, _) = try makeService(transport: googleTransport())
        let tokens = TokenSet(accessToken: "a", refreshToken: nil, expiresAt: TestClock.monday.addingTimeInterval(3600), idToken: nil)
        do {
            try await service.register(tokens: tokens, vendor: .google, includeTeams: false)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? CalendarError, .malformed("the provider did not return a refresh token"))
        }
    }

    func testBusyTimeBlocksTheScheduler() async throws {
        let (service, store, _) = try makeService(transport: googleTransport())
        try await service.register(tokens: TokenSet(accessToken: "a", refreshToken: "r", expiresAt: TestClock.monday.addingTimeInterval(3600), idToken: idToken("me@acme.test")), vendor: .google, includeTeams: false)
        var workspace = try store.loadWorkspace()
        workspace.tasks = [WorkTask(title: "t", projectID: Fixtures.projectAID, estimateMinutes: 60)]
        let plan = Scheduler.plan(SchedulerInput(workspace: workspace, now: TestClock.monday, calendar: TestClock.calendar))
        XCTAssertEqual(plan.placements.first?.blocks.first?.start, TestClock.date(2026, 11, 30, 10))
    }
}

final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) {
        self.value = value
    }

    var now: Date {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }
}
