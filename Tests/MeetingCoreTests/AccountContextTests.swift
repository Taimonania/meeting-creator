import Foundation
import MeetingCore

@MainActor
func multiAccountChecks() async throws {
    let first = MeetingAccount(selection: .init(accountID: "wellenwerk", tenantID: UUID()),
                               username: "alex@wellenwerk.example.invalid")
    let second = MeetingAccount(selection: .init(accountID: "mondfarn", tenantID: UUID()),
                                username: "mika@mondfarn.example.invalid")
    let cache = MockMSAL(accounts: [first], nextSignIn: second)
    let suite = "MeetingCoreTests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { throw MeetingError.message("Test preferences unavailable.") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let client = UUID()
    let context = AccountContext(cache: cache, defaults: defaults, clientID: client, tenantID: nil)
    let scopes = ["Calendars.ReadWrite", "OnlineMeetings.ReadWrite", "User.ReadBasic.All"]

    // A single previously cached account migrates, while adding a second leaves both in MSAL.
    try check(context.resolve() == first)
    let firstToken = try await context.authorize(first, scopes: scopes, remember: true)
    try check(context.selection == first.selection)
    _ = try await context.add(prompt: .selectAccount)
    try check(cache.accounts == [first, second])
    try check(cache.prompts == [.selectAccount])
    try check(cache.removed.isEmpty)
    try check(context.selection == second.selection)

    // A second process can open the same preference domain. Overrides never write the default.
    let restored = AccountContext(cache: cache, defaults: defaults, clientID: client, tenantID: nil)
    try check(restored.resolve() == second)
    let explicit = try restored.resolve(upn: first.username.uppercased())
    _ = try await restored.authorize(explicit, scopes: scopes)
    try check(restored.resolve() == second)
    try await expectAccountError { try restored.resolve(upn: "unknown@example.invalid") }

    let secondToken = try await restored.authorize(second, scopes: scopes)
    _ = try await restored.authorize(first, scopes: scopes, remember: true)
    try check(restored.resolve() == first)
    try check(cache.prompts == [.selectAccount])
    try check(cache.silent.map(\.account) == [first, first, second, first])
    try check(cache.silent.allSatisfy { $0.scopes == scopes })

    // Both Graph sessions keep their own bearer even after selection changes.
    try await checkGraph(firstToken, expectedBearer: "fixture-wellenwerk")
    try await checkGraph(secondToken, expectedBearer: "fixture-mondfarn")

    let guest = MeetingAccount(selection: .init(accountID: first.selection.accountID, tenantID: second.selection.tenantID),
                               username: first.username)
    cache.accounts.append(guest)
    try await expectAccountError { try restored.resolve(upn: first.username) }
    cache.silentOverride = guest
    try await expectAccountError { try await restored.authorize(first, scopes: scopes, remember: true) }
    cache.silentOverride = second
    try await expectAccountError { try await restored.authorize(first, scopes: scopes, remember: true) }
    cache.silentOverride = nil
    try check(restored.resolve() == first)

    cache.nextSignIn = nil
    try await expectAccountError { try await restored.add(prompt: .login) }
    try check(cache.prompts == [.selectAccount, .login])
    try check(restored.resolve() == first)

    cache.nextSignIn = second
    _ = try await restored.add(prompt: .reauthenticate(second), remember: false)
    try check(restored.resolve() == first)
    cache.nextSignIn = first
    try await expectAccountError { try await restored.add(prompt: .reauthenticate(second)) }
    try check(restored.resolve() == first)

    try restored.remove(second)
    try check(cache.removed == [second])
    try check(restored.resolve() == first)
    try check(cache.accounts == [first, guest])

    cache.nextSignIn = second
    _ = try await restored.add(prompt: .login)
    try restored.remove(first)
    try check(cache.accounts == [second])
    try check(restored.resolve() == second)
    try restored.remove(second)
    cache.accounts = [first]
    try await expectAccountError { try restored.resolve() }
    try check(restored.resolve(upn: first.username) == first)
}

@MainActor
private final class MockMSAL: AccountTokenCache {
    var accounts: [MeetingAccount]
    var nextSignIn: MeetingAccount?
    var silentOverride: MeetingAccount?
    var silent: [(account: MeetingAccount, scopes: [String])] = []
    var prompts: [AccountPrompt] = []
    var removed: [MeetingAccount] = []

    init(accounts: [MeetingAccount], nextSignIn: MeetingAccount) {
        self.accounts = accounts
        self.nextSignIn = nextSignIn
    }

    func allAccounts() throws -> [MeetingAccount] { accounts }

    func acquireTokenSilent(for account: MeetingAccount, scopes: [String]) async throws -> AccountToken {
        silent.append((account, scopes))
        return token(for: silentOverride ?? account)
    }

    func acquireToken(prompt: AccountPrompt) async throws -> AccountToken {
        prompts.append(prompt)
        guard let nextSignIn else { throw MeetingError.message("Fixture login cancelled.") }
        if !accounts.contains(nextSignIn) { accounts.append(nextSignIn) }
        return token(for: nextSignIn)
    }

    func remove(_ account: MeetingAccount) throws {
        removed.append(account)
        accounts.removeAll { $0.selection.accountID == account.selection.accountID }
    }

    private func token(for account: MeetingAccount) -> AccountToken {
        AccountToken(account: account, displayName: nil, accessToken: "fixture-\(account.selection.accountID)")
    }
}

private func checkGraph(_ token: AccountToken, expectedBearer: String) async throws {
    let transport = AccountGraph(expectedBearer: expectedBearer)
    let http = GraphHTTP(token: token.accessToken) { try await transport.load($0) }
    let service = MeetingService(send: http.send)
    let start = Date().addingTimeInterval(3600)
    _ = try await service.search("Beispiel")
    _ = try await service.busyTimes(in: DateInterval(start: start, duration: 86400))
    let meeting = try await service.create(MeetingDraft(title: "Team Alle", start: start, duration: 30,
                                                       people: [], recordingMode: .videoAndTranscript))
    try check(meeting.recordAutomatically)
    let requests = await transport.requests
    try check(requests == [
        "GET /v1.0/users", "GET /v1.0/me/calendarView", "POST /v1.0/me/events",
        "GET /v1.0/me/onlineMeetings", "PATCH /v1.0/me/onlineMeetings/options",
        "GET /v1.0/me/onlineMeetings/options",
    ])
}

private actor AccountGraph {
    let expectedBearer: String
    private(set) var requests: [String] = []

    init(expectedBearer: String) { self.expectedBearer = expectedBearer }

    func load(_ request: URLRequest) throws -> (Data, URLResponse) {
        try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(expectedBearer)")
        guard let url = request.url, let method = request.httpMethod,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            throw MeetingError.message("Invalid fixture request.")
        }
        let route = "\(method) \(url.path)"
        requests.append(route)
        let json = switch route {
        case "GET /v1.0/users", "GET /v1.0/me/calendarView": #"{"value":[]}"#
        case "POST /v1.0/me/events": #"{"id":"event","onlineMeeting":{"joinUrl":"https://teams.example.invalid/join"}}"#
        case "GET /v1.0/me/onlineMeetings":
            #"{"value":[{"id":"options","recordAutomatically":false,"allowRecording":true,"allowTranscription":true,"meetingSpokenLanguageTag":"de-DE"}]}"#
        case "PATCH /v1.0/me/onlineMeetings/options": "{}"
        case "GET /v1.0/me/onlineMeetings/options":
            #"{"id":"options","recordAutomatically":true,"allowRecording":true,"allowTranscription":true,"meetingSpokenLanguageTag":"de-DE"}"#
        default: throw MeetingError.message("Unexpected fixture request.")
        }
        return (Data(json.utf8), response)
    }
}

private func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    guard try condition() else { throw MeetingError.message("Account check failed at line \(line).") }
}

@MainActor
private func expectAccountError(_ work: () async throws -> Any, line: Int = #line) async throws {
    do { _ = try await work() }
    catch is MeetingError { return }
    throw MeetingError.message("Expected an account error at line \(line).")
}
