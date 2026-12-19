import AppKit
import AuthenticationServices
import MeetingCore
@preconcurrency import MSAL
import SwiftUI
#if DEBUG
import OSLog
#endif

@MainActor
final class Authentication {
    struct Configuration: Decodable {
        let clientID: UUID
        let tenantID: UUID?

        static let overrideURL = URL.applicationSupportDirectory.appending(path: "MeetingCreator/Entra.json")
        static var usesCustomRegistration: Bool { FileManager.default.fileExists(atPath: overrideURL.path) }

        static func load() throws -> Self {
            if usesCustomRegistration {
                return try JSONDecoder().decode(Self.self, from: Data(contentsOf: overrideURL))
            }
            guard let url = Bundle.main.url(forResource: "Entra", withExtension: "json") else {
                throw MeetingError.message("This build needs a MeetingCreator Entra client ID.")
            }
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        }
    }

    static var isolatedSpike: Bool {
        ProcessInfo.processInfo.environment["MEETING_CREATOR_ACCOUNT_SPIKE"] == "1"
    }

    private let cache: MSALAccountCache
    private let context: AccountContext
    private let configuration: Configuration
    private(set) var displayName: String?

    init() throws {
        #if DEBUG
        _ = Self.configureDiagnostics
        #endif
        configuration = try Configuration.load()
        cache = try MSALAccountCache(configuration: configuration)
        let defaults: UserDefaults
        if Self.isolatedSpike {
            guard let isolated = UserDefaults(suiteName: "com.taimonania.meetingcreator.account-spike") else {
                throw MeetingError.message("Could not open the spike preferences.")
            }
            defaults = isolated
        } else {
            defaults = .standard
        }
        context = AccountContext(cache: cache, defaults: defaults,
                                 clientID: configuration.clientID, tenantID: configuration.tenantID)
    }

    #if DEBUG
    private static let diagnosticLog = Logger(subsystem: "com.taimonania.meetingcreator", category: "MicrosoftSignIn")

    private static let configureDiagnostics: Void = {
        guard UserDefaults.standard.bool(forKey: "MeetingCreatorMSALDiagnostics") else { return }
        let logger = diagnosticLog
        let config = MSALGlobalConfig.loggerConfig
        config.logLevel = .verbose
        config.setLogCallback { _, message, containsPII in
            guard !containsPII, let message else { return }
            logger.debug("\(message, privacy: .public)")
        }
    }()
    #endif

    static func message(_ error: Error) -> String {
        let value = error as NSError
        guard value.domain == MSALErrorDomain else { return error.localizedDescription }
        let details = [value.userInfo[MSALOAuthErrorKey] as? String,
                       value.userInfo[MSALOAuthSubErrorKey] as? String].compactMap { $0 }.joined(separator: ", ")
        return "Microsoft sign-in failed (MSAL \(value.code)\(details.isEmpty ? "" : ", " + details)). Check the sign-in or consent prompt."
    }

    func accounts() throws -> [MeetingAccount] { try cache.allAccounts() }

    func signIn(prompt: AccountPrompt) async throws -> Session {
        try await makeSession(context.add(prompt: prompt))
    }

    func remove(_ account: MeetingAccount) throws {
        try context.remove(account)
    }

    func session(upn: String? = nil, account: MeetingAccount? = nil, remember: Bool = false) async throws -> Session {
        let selected = try account ?? context.resolve(upn: upn)
        return try await makeSession(context.authorize(selected, scopes: MSALAccountCache.scopes, remember: remember))
    }

    private func makeSession(_ token: AccountToken) -> Session {
        displayName = token.displayName
        let selection = token.account.selection
        let http = GraphHTTP(token: token.accessToken)
        return Session(service: MeetingService(send: http.send),
                       store: LocalStore(account: "\(configuration.clientID)/\(selection.tenantID)/\(selection.accountID)"),
                       username: token.account.username, account: token.account)
    }

    // The probe reports outcomes only. It never writes the selection or opens the auth UI.
    func probeAccounts() async throws {
        let accounts = try accounts()
        let cachedIDs = Set(accounts.map(\.selection.accountID))
        print("MSAL cache: \(cachedIDs.count) account(s), \(Set(accounts.map(\.selection.tenantID)).count) tenant(s)")
        let sso = ASAuthorizationSingleSignOnProvider(identityProvider: URL(string: "https://login.microsoftonline.com/common")!)
        print("Enterprise SSO provider available: \(sso.canPerformAuthorization ? "yes" : "no")")
        do {
            let deviceIDs = try await cache.deviceAccountIDs()
            print("Device/SSO enumeration: \(deviceIDs.subtracting(cachedIDs).count) additional account(s) visible")
        } catch { print("Device/SSO enumeration failed: \((error as NSError).code)") }
        for (index, account) in accounts.enumerated() {
            let label = "Account \(index + 1)"
            do {
                let token = try await context.authorize(account, scopes: MSALAccountCache.scopes)
                let http = GraphHTTP(token: token.accessToken)
                print("\(label): silent token OK (account and tenant matched)")
                let now = Date()
                let format = ISO8601DateFormatter()
                var calendar = GraphRequest(["me", "calendarView"])
                calendar.query = [.init(name: "startDateTime", value: format.string(from: now)),
                                  .init(name: "endDateTime", value: format.string(from: now.addingTimeInterval(86400))),
                                  .init(name: "$top", value: "1"), .init(name: "$select", value: "id")]
                await probeGET(calendar, label: label, http: http)
                var profile = GraphRequest(["me"])
                profile.query = [.init(name: "$select", value: "id")]
                await probeGET(profile, label: label, http: http)
            } catch { print("\(label): silent token failed (\((error as NSError).code))") }
        }
    }

    private func probeGET(_ request: GraphRequest, label: String, http: GraphHTTP) async {
        let endpoint = "/" + request.path.joined(separator: "/")
        do {
            _ = try await http.send(request)
            print("\(label): \(endpoint) OK")
        } catch let failure as GraphFailure {
            print("\(label): \(endpoint) HTTP \(failure.status)")
        } catch {
            print("\(label): \(endpoint) failed (\((error as NSError).code))")
        }
    }
}

@MainActor
private final class MSALAccountCache: AccountTokenCache {
    static let scopes = ["Calendars.ReadWrite", "OnlineMeetings.ReadWrite", "User.ReadBasic.All"]
    private static let consumerTenant = UUID(uuidString: "9188040d-6c67-4c5b-b112-36a304b66dad")
    private let app: MSALPublicClientApplication
    private let authority: MSALAADAuthority
    private let configuredTenant: UUID?

    init(configuration: Authentication.Configuration) throws {
        configuredTenant = configuration.tenantID
        authority = try Self.authority(for: configuredTenant)
        let config = MSALPublicClientApplicationConfig(clientId: configuration.clientID.uuidString.lowercased(),
            redirectUri: "msauth.com.taimonania.meetingcreator://auth", authority: authority)
        config.cacheConfig.keychainSharingGroup = "com.taimonania.meetingcreator"
        app = try MSALPublicClientApplication(configuration: config)
    }

    private static func authority(for tenantID: UUID?) throws -> MSALAADAuthority {
        let directory = tenantID?.uuidString.lowercased() ?? "organizations"
        return try MSALAADAuthority(url: URL(string: "https://login.microsoftonline.com/\(directory)")!)
    }

    private func meetingAccount(_ account: MSALAccount, tenant: String?) -> MeetingAccount? {
        guard let id = account.identifier, let tenant, let tenantID = UUID(uuidString: tenant),
              tenantID != Self.consumerTenant, configuredTenant == nil || configuredTenant == tenantID,
              let username = account.username, !username.isEmpty else { return nil }
        return MeetingAccount(selection: .init(accountID: id, tenantID: tenantID), username: username)
    }

    func allAccounts() throws -> [MeetingAccount] {
        let accounts = try app.allAccounts().flatMap { account -> [MeetingAccount] in
            let profiles = (account.tenantProfiles ?? []).compactMap { meetingAccount(account, tenant: $0.tenantId) }
            if !profiles.isEmpty { return profiles }
            return [meetingAccount(account, tenant: account.homeAccountId?.tenantId)].compactMap { $0 }
        }
        return Array(Set(accounts)).sorted {
            if $0.username != $1.username { return $0.username.localizedStandardCompare($1.username) == .orderedAscending }
            return $0.selection.tenantID.uuidString < $1.selection.tenantID.uuidString
        }
    }

    func deviceAccountIDs() async throws -> Set<String> {
        let parameters = MSALAccountEnumerationParameters()
        parameters.returnOnlySignedInAccounts = false
        return try await withCheckedThrowingContinuation { continuation in
            app.accountsFromDevice(for: parameters) { accounts, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: Set((accounts ?? []).compactMap(\.identifier))) }
            }
        }
    }

    private func cachedAccount(_ account: MeetingAccount) throws -> MSALAccount {
        guard let cached = try app.allAccounts().first(where: { $0.identifier == account.selection.accountID }) else {
            throw MeetingError.message("That Microsoft account is no longer cached.")
        }
        return cached
    }

    private func accountToken(_ result: MSALResult) throws -> AccountToken {
        guard let account = meetingAccount(result.account, tenant: result.tenantProfile.tenantId) else {
            throw MeetingError.message("Microsoft did not return an account for the configured organization.")
        }
        return AccountToken(account: account, displayName: result.tenantProfile.claims?["name"] as? String,
                            accessToken: result.accessToken)
    }

    func acquireTokenSilent(for account: MeetingAccount, scopes: [String]) async throws -> AccountToken {
        let parameters = MSALSilentTokenParameters(scopes: scopes, account: try cachedAccount(account))
        parameters.authority = try Self.authority(for: account.selection.tenantID)
        let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MSALResult, Error>) in
            app.acquireTokenSilent(with: parameters) { result, error in
                Self.complete(result, error, continuation)
            }
        }
        return try accountToken(result)
    }

    func acquireToken(prompt: AccountPrompt) async throws -> AccountToken {
        let controller = NSHostingController(rootView:
            Text("Complete sign-in in the Microsoft window.").frame(width: 420, height: 120))
        let window = NSWindow(contentViewController: controller)
        window.title = "Sign in to MeetingCreator"
        window.styleMask = [.titled]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 420, height: 120))
        controller.view.frame = NSRect(x: 0, y: 0, width: 420, height: 120)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // The Enterprise SSO extension uses this window as its presentation anchor.
        defer { window.close() }
        await Task.yield()

        let web = MSALWebviewParameters(authPresentationViewController: controller)
        let parameters = MSALInteractiveTokenParameters(scopes: Self.scopes, webviewParameters: web)
        parameters.promptType = switch prompt {
        case .standard: .default
        case .selectAccount: .selectAccount
        case .login: .login
        }
        parameters.authority = authority
        let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MSALResult, Error>) in
            app.acquireToken(with: parameters) { result, error in
                Self.complete(result, error, continuation)
            }
        }
        return try accountToken(result)
    }

    private nonisolated static func complete(_ result: MSALResult?, _ error: Error?,
                                             _ continuation: CheckedContinuation<MSALResult, Error>) {
        if let result { continuation.resume(returning: result) }
        else { continuation.resume(throwing: error ?? MeetingError.message("Microsoft did not return an access token.")) }
    }

    func remove(_ account: MeetingAccount) throws {
        try app.remove(cachedAccount(account))
    }
}

struct Session {
    let service: MeetingService
    let store: LocalStore
    let username: String
    let account: MeetingAccount?

    func create(_ draft: MeetingDraft) async throws -> CreatedMeeting {
        do {
            let result = try await service.create(draft)
            try? store.rememberInvitees(draft.people)
            return result
        } catch let pending as RecordingPending {
            try? store.rememberInvitees(draft.people)
            throw pending
        }
    }

    func create(_ input: CreateInput) async throws -> CreatedMeeting {
        if let sentence = input.sentence {
            guard input.title == nil, input.start == nil, input.duration == nil,
                  input.attendees == nil, input.presets == nil else {
                throw MeetingError.message("Use sentence or the structured meeting fields.")
            }
            let context = MeetingSentence()
            let presets = try store.presets()
            let recognition = await RecognitionPreferences.recognition()
            let (fields, _) = try await recognition.extract(sentence, context: context, presets: presets)
            let result = try await context.resolve(fields, presets: presets, search: service.search)
            if let issue = result.issues.first {
                let addresses = issue.candidates.map(\.email).joined(separator: ", ")
                throw MeetingError.message([issue.message, addresses].filter { !$0.isEmpty }.joined(separator: " "))
            }
            guard let minutes = result.minutes else { throw MeetingError.message("Uhrzeit fehlt.") }
            let start = try context.start(day: result.day, minutes: minutes)
            let mode = RecordingMode(automatic: input.recordAutomatically ?? result.recording,
                                     legacyVideo: input.recordVideo, legacyTranscript: input.recordTranscript)
            return try await create(.init(title: result.title, start: start, duration: result.duration,
                                                  people: result.selection.people, recordingMode: mode))
        }
        guard let title = input.title, let startText = input.start else {
            throw MeetingError.message("Provide title and start, or a sentence.")
        }
        let start = try MeetingTime.parse(startText)
        let recordingMode = RecordingMode(automatic: input.recordAutomatically,
                                          legacyVideo: input.recordVideo, legacyTranscript: input.recordTranscript)
        let presetPeople = try Preset.resolve(input.presets ?? [], in: store.presets())
        let people = try await service.resolve(input.attendees ?? [])
        let draft = MeetingDraft(title: title, start: start, duration: input.duration ?? 30,
                                 people: presetPeople + people, recordingMode: recordingMode)
        return try await create(draft)
    }
}

struct CreateInput: Decodable {
    let title: String?
    let start: String?
    let sentence: String?
    let duration: Int?
    let attendees: [String]?
    let presets: [String]?
    let recordAutomatically: Bool?
    let recordVideo: Bool?
    let recordTranscript: Bool?

    enum CodingKeys: String, CodingKey {
        case title, start, sentence, duration, attendees, presets
        case recordAutomatically = "record_automatically"
        case recordVideo = "record_video"
        case recordTranscript = "record_transcript"
    }
}
