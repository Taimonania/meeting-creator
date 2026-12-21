import AppKit
import MeetingCore
import Observation

enum MenuPage { case meeting, presets, settings }

@MainActor
@Observable
final class MenuModel {
    var page = MenuPage.meeting
    var confirmingSignOut = false
    var openCount = 0
    var popoverIsOpen = false
    var popoverMaxHeight: CGFloat = 600
    private(set) var accounts: [MeetingAccount] = []
    private(set) var activeAccount: MeetingAccount?
    private(set) var defaultAccount: MeetingAccount?
    private(set) var accountsNeedingSignIn: Set<CachedAccountSelection> = []
    private var accountStatusRevision = 0
    var username: String?
    var displayName: String?
    var restoring = true
    var presets: [Preset] = []
    var notice: String?
    var created: CreatedMeeting?
    var pending: RecordingPending?
    private var pendingAccount: MeetingAccount?
    var directoryScope = DirectoryScope.all {
        didSet {
            if fixture == nil { Authentication.preferences.set(directoryScope.rawValue, forKey: DirectoryScope.key) }
        }
    }
    var busy = false
    private(set) var accountGeneration = 0
    private var auth: Authentication?
    private let fixture: UITestFixture?
    private static let recordingDefaultKey = "RecordNewMeetings"
    var recordNewMeetings = true {
        didSet {
            if !isFixture { UserDefaults.standard.set(recordNewMeetings, forKey: Self.recordingDefaultKey) }
        }
    }
    var recordingLanguage = RecordingLanguage.german {
        didSet {
            if !isFixture { RecordingLanguagePreference.value = recordingLanguage }
        }
    }
    private static let timeBandStartKey = "TimeBandStart"
    private static let timeBandHoursKey = "TimeBandHours"
    var timeBandViewport = TimeBandViewport.standard {
        didSet {
            guard !isFixture else { return }
            UserDefaults.standard.set(timeBandViewport.start, forKey: Self.timeBandStartKey)
            UserDefaults.standard.set(timeBandViewport.hours, forKey: Self.timeBandHoursKey)
        }
    }
    var isFixture: Bool { fixture != nil || Authentication.usesAccountFixture }
    var recognitionOptions = RecognitionOptions() {
        didSet { if !isFixture { RecognitionPreferences.options = recognitionOptions } }
    }
    private(set) var claudeExecutable: URL?
    private var claudeLogin: ClaudeLogin?
    private var discovery: Task<Void, Never>?
    private var jevKey: String?
    private(set) var warmClaude: WarmClaude?
    private(set) var jevKeyReadError: String?
    private(set) var jevConnection: ProviderConnection?
    private(set) var claudeConnection: ProviderConnection?
    private var providerFixture: RecognitionFixture.JevCard?
    var jevKeySuffix: String? {
        jevKey.map { $0.count > 4 ? String($0.suffix(4)) : "••••" }
    }
    var recognitionFixture: RecognitionFixture.Mode?

    var claudeAccess: ProviderAccess {
        if isFixture {
            return providerFixture == .empty ? .warning("In Claude Code anmelden.")
                : .ready("Angemeldet als alex@example.invalid")
        }
        if discovery != nil && claudeConnection != .checking { return .checking }
        if claudeExecutable == nil { return .warning("Claude Code installieren und anmelden.") }
        guard let claudeLogin, claudeLogin.usesSubscription else { return .warning("In Claude Code anmelden.") }
        return .ready(claudeLogin.email.map { "Angemeldet als \($0)" } ?? "Angemeldet")
    }

    var jevAccess: ProviderAccess {
        if let jevKeyReadError { return .warning(jevKeyReadError) }
        guard let jevKeySuffix else { return .warning("Kein Jev-Schlüssel gespeichert.") }
        return .ready("Schlüssel gespeichert · …\(jevKeySuffix)")
    }

    func waitForRecognition() async { await discovery?.value }

    private func discoverInBackground() {
        discovery = Task { [weak self] in
            await self?.discoverRecognition()
            self?.discovery = nil
        }
    }

    func discoverRecognition() async {
        guard !isFixture else { return }
        let executable = await SentenceRecognition.findClaude()
        let login = if let executable { await SentenceRecognition.login(executable) } else { nil as ClaudeLogin? }
        guard !Task.isCancelled else { return }
        if executable != claudeExecutable || login?.usesSubscription != claudeLogin?.usesSubscription {
            warmClaude?.shutdown()
            warmClaude = nil
        }
        claudeExecutable = executable
        claudeLogin = login
        if let executable, login?.usesSubscription == true {
            if warmClaude == nil { warmClaude = WarmClaude(executable: executable) }
            await warmClaude?.warm()
        }
    }

    func warmRecognition() {
        guard !isFixture else { return }
        if let warmClaude { Task { await warmClaude.warm() } }
        else if discovery == nil { discoverInBackground() }
    }

    func stopRecognition() {
        discovery?.cancel()
        warmClaude?.shutdown()
    }

    enum ProviderAccess {
        case ready(String), warning(String), checking
    }

    enum ProviderConnection: Equatable {
        case checking, connected(Date), failed(String)
    }

    func useProviderFixture(_ mode: RecognitionFixture.JevCard) {
        guard isFixture else { return }
        providerFixture = mode
        jevKey = mode == .empty ? nil : "fixture-jev-abcd"
        switch mode {
        case .empty, .saved:
            break
        case .checking:
            jevConnection = .checking
            claudeConnection = .checking
        case .connected:
            let time = Date(timeIntervalSince1970: 1_797_854_340)
            jevConnection = .connected(time)
            claudeConnection = .connected(time)
        case .failed:
            jevConnection = .failed("Jev hat den Schlüssel abgelehnt. Prüfe oder ersetze ihn.")
            claudeConnection = .failed("Claude Code konnte den Testsatz nicht auswerten. Versuche es erneut.")
        }
    }

    func checkClaudeConnection() async {
        guard !isFixture, claudeConnection != .checking else { return }
        claudeConnection = .checking
        if let discovery { await discovery.value }
        else { await discoverRecognition() }
        guard let claude = warmClaude else {
            if case .warning(let reason) = claudeAccess { claudeConnection = .failed(reason) }
            else { claudeConnection = .failed("Claude Code ist nicht bereit.") }
            return
        }
        do {
            _ = try await claude.analyze("Demo morgen um 13:15", context: MeetingSentence(),
                                         catalog: RecognitionCatalog(presets: []))
            claudeConnection = .connected(.now)
        } catch is CancellationError {
            claudeConnection = nil
        } catch {
            claudeConnection = .failed("Claude Code konnte den Testsatz nicht auswerten. Versuche es erneut.")
        }
    }

    func saveJevKey(_ key: String) throws {
        guard !isFixture else { return }
        try RecognitionPreferences.saveKey(key)
        jevKey = try RecognitionPreferences.readKey()
        guard jevKey == key else { throw MeetingError.message("Der Jev-Schlüssel konnte nicht bestätigt werden.") }
        jevKeyReadError = nil
        jevConnection = nil
    }

    func removeJevKey() throws {
        guard !isFixture else { return }
        try RecognitionPreferences.deleteKey()
        jevKey = nil
        jevKeyReadError = nil
        jevConnection = nil
    }

    func checkJevConnection() async {
        guard !isFixture, let key = jevKey, jevConnection != .checking else { return }
        jevConnection = .checking
        do {
            try await JevRecognition(key: key).checkConnection()
            if key == jevKey { jevConnection = .connected(.now) }
        } catch is CancellationError {
            if key == jevKey { jevConnection = nil }
        } catch {
            if key == jevKey { jevConnection = .failed((error as? MeetingError)?.localizedDescription
                                                      ?? "Die Verbindung zu Jev ist fehlgeschlagen.") }
        }
    }

    func jevAnalyzer() -> JevRecognition? {
        guard recognitionOptions.jevEnabled, let jevKey else { return nil }
        return JevRecognition(key: jevKey)
    }

    func recognitionCatalog(included: [Person] = []) -> RecognitionCatalog {
        let store = try? auth?.globalStore()
        let recent = (try? store?.recentInvitees()) ?? []
        return RecognitionCatalog(accounts: accounts, presets: presets, people: included + Array(recent.prefix(30)))
    }

    var filledFixture: Bool { fixture?.filled == true }
    var timeFixture: TimeFixture? { fixture?.timeFixture }
    var presetFixture: PresetFixture? { fixture?.presetFixture }

    init(fixture: UITestFixture? = nil, signedOut: Bool = false) {
        self.fixture = fixture
        if let fixture {
            timeBandViewport = fixture.timeFixture?.axisViewport ?? .standard
            restoring = false
            if !signedOut {
                applyFixtureSession(fixture.session)
                do { presets = try fixture.session.store.presets() }
                catch { notice = error.localizedDescription }
            }
            return
        }
        directoryScope = DirectoryScope.read(from: Authentication.preferences)
        if !isFixture {
            recordNewMeetings = UserDefaults.standard.object(forKey: Self.recordingDefaultKey) as? Bool ?? true
            recordingLanguage = RecordingLanguagePreference.value
            let defaults = UserDefaults.standard
            timeBandViewport = TimeBandViewport(start: defaults.object(forKey: Self.timeBandStartKey) as? Int ?? TimeBandViewport.standard.start,
                                                hours: defaults.object(forKey: Self.timeBandHoursKey) as? Int ?? TimeBandViewport.standard.hours)
            recognitionOptions = RecognitionPreferences.options
            do { jevKey = try RecognitionPreferences.readKey() }
            catch { jevKeyReadError = error.localizedDescription }
            discoverInBackground()
        }
        do {
            auth = try Authentication()
        } catch { notice = Authentication.message(error) }
        Task { [weak self] in
            await self?.restoreSession()
        }
    }

    private func applyFixtureSession(_ session: Session) {
        username = session.username
        displayName = "Alex Beispiel"
        let account = session.account ?? MeetingAccount(selection: .init(accountID: "ui-fixture",
            tenantID: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!),
            username: session.username, organization: "Firma A")
        activeAccount = account
        defaultAccount = account
        accounts = [account]
    }

    private func restoreSession() async {
        defer { restoring = false }
        do {
            accounts = try auth?.accounts() ?? []
            guard let auth else { return }
            presets = try auth.globalStore().presets()
            defaultAccount = auth.defaultAccount
            guard let defaultAccount else { return }
            do { apply(try await auth.session(account: defaultAccount, remember: true)) }
            catch {
                if Authentication.requiresSignIn(error) { accountsNeedingSignIn.insert(defaultAccount.selection) }
            }
        } catch { /* Leave the account picker and sign-in available. */ }
    }

    private func apply(_ authenticated: Session) {
        activeAccount = authenticated.account
        defaultAccount = authenticated.account
        if let activeAccount { accountsNeedingSignIn.remove(activeAccount.selection) }
        username = authenticated.username
        displayName = auth?.displayName
    }

    private func session() async throws -> Session {
        try Task.checkCancellation()
        if let fixture {
            guard username != nil else { throw MeetingError.message("Sign in to the fixture account first.") }
            return fixture.session
        }
        guard let auth, let activeAccount else { throw MeetingError.message("Choose a Microsoft account first.") }
        let current = accountGeneration
        let authenticated = try await auth.session(account: activeAccount)
        guard current == accountGeneration else { throw CancellationError() }
        try Task.checkCancellation()
        return authenticated
    }

    func signIn(prompt: AccountPrompt? = nil) async {
        await action {
            if let fixture {
                resetAccountState()
                applyFixtureSession(fixture.session)
                presets = try fixture.session.store.presets()
                return
            }
            if auth == nil { auth = try Authentication() }
            guard let auth else { return }
            let authenticated = try await auth.signIn(prompt: prompt ?? (accounts.isEmpty ? .standard : .selectAccount))
            resetAccountState()
            apply(authenticated)
            accounts = try auth.accounts()
            presets = try auth.globalStore().presets()
        }
    }

    func refreshAccountSignInStatus() async {
        guard let auth, !restoring else { return }
        let generation = accountGeneration
        let revision = accountStatusRevision
        await withTaskGroup(of: (CachedAccountSelection, Bool?).self) { group in
            for account in accounts {
                group.addTask { (account.selection, await auth.accountNeedsSignIn(account)) }
            }
            for await (selection, needsSignIn) in group {
                guard !Task.isCancelled, generation == accountGeneration, revision == accountStatusRevision,
                      accounts.contains(where: { $0.selection == selection }), let needsSignIn else { continue }
                if needsSignIn { accountsNeedingSignIn.insert(selection) }
                else { accountsNeedingSignIn.remove(selection) }
            }
        }
    }

    func reauthenticate(_ account: MeetingAccount) async {
        if fixture != nil { await signIn(prompt: .login); return }
        await action {
            guard let auth else { return }
            if let authenticated = try await auth.reauthenticate(account, asDefault: account == defaultAccount) {
                resetAccountState()
                apply(authenticated)
            }
            accounts = try auth.accounts()
            accountStatusRevision += 1
            accountsNeedingSignIn.remove(account.selection)
        }
    }

    @discardableResult
    func selectAccount(_ account: MeetingAccount) async -> Bool {
        guard account != activeAccount else { return true }
        await action {
            guard let auth else { return }
            do {
                let authenticated = try await auth.session(account: account, remember: true)
                resetAccountState()
                apply(authenticated)
            } catch {
                if Authentication.requiresSignIn(error) { accountsNeedingSignIn.insert(account.selection) }
                throw error
            }
        }
        return activeAccount?.selection == account.selection
    }

    func signOut(_ account: MeetingAccount? = nil) async {
        await action {
            let target = account ?? activeAccount
            if let target { try auth?.remove(target) }
            if target?.selection.accountID == defaultAccount?.selection.accountID {
                username = nil
                displayName = nil
                activeAccount = nil
                defaultAccount = nil
                resetAccountState()
            }
            accounts = try auth?.accounts() ?? []
            accountsNeedingSignIn.formIntersection(accounts.map(\.selection))
        }
    }

    func accountLabel(_ account: MeetingAccount) -> String {
        if accounts.filter({ $0.username.caseInsensitiveCompare(account.username) == .orderedSame }).count > 1 {
            return "\(account.username) · \(account.selection.tenantID.uuidString.prefix(8))"
        }
        return account.username
    }

    func accountAlias(_ account: MeetingAccount) -> String {
        account.directoryName
    }

    func accountMatching(_ alias: String) throws -> MeetingAccount {
        // A complete, unique alias is required before a sentence can change the sender.
        let matches = accounts.filter { account in
            [accountAlias(account), account.username, accountLabel(account)]
                .contains { $0.caseInsensitiveCompare(alias) == .orderedSame }
        }
        guard matches.count == 1, let match = matches.first else {
            throw MeetingError.message(matches.isEmpty ? "Konto nicht gefunden. Wähle den Absender im Menü."
                                       : "Kontoname ist mehrdeutig. Wähle den Absender im Menü.")
        }
        return match
    }

    private func resetAccountState() {
        accountGeneration += 1
        confirmingSignOut = false
        created = nil
        pending = nil
    }

    func search(_ query: String, progress: @MainActor @Sendable (DirectoryResults) -> Void = { _ in }) async throws -> DirectoryResults {
        if let fixture { return try await .single(fixture.session.service.search(query)) }
        guard let auth, let activeAccount else { throw MeetingError.message("Wähle ein Absenderkonto.") }
        return try await auth.directory(sender: activeAccount).lookup(.prefix(query), progress: progress)
    }

    func sentenceSession(for account: MeetingAccount? = nil) async throws -> Session {
        if let account, account != activeAccount, let auth {
            return try await auth.session(account: account)
        }
        return try await session()
    }

    func busyTimes(in week: DateInterval) async throws -> [CalendarBusyTime] {
        try await session().service.busyTimes(in: week)
    }

    func create(_ draft: MeetingDraft, account: MeetingAccount? = nil) async {
        await action {
            created = nil
            pending = nil
            pendingAccount = nil
            do { created = try await sentenceSession(for: account).create(draft) }
            catch let failure as RecordingPending {
                pending = failure
                pendingAccount = account ?? activeAccount
                notice = failure.reason
            }
        }
    }

    func retryRecording() async {
        guard let pending else { return }
        await action {
            created = try await sentenceSession(for: pendingAccount).service.retryRecording(pending)
            self.pending = nil
        }
    }

    func savePreset(_ preset: Preset, replacing id: String?) async {
        await action {
            let store = try localStore()
            try store.savePreset(preset, replacing: id)
            presets = try store.presets()
        }
    }

    func deletePreset(_ preset: Preset) async {
        await action {
            let store = try localStore()
            try store.deletePreset(preset.id)
            presets = try store.presets()
        }
    }

    private func localStore() throws -> LocalStore {
        if let fixture { return fixture.session.store }
        guard let auth else { throw MeetingError.message("MeetingCreator needs its Entra configuration.") }
        return try auth.globalStore()
    }

    private func action(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do { try await work() }
        catch { notice = Authentication.message(error) }
    }
}

@MainActor
enum RecordingLanguagePreference {
    private static let key = "MeetingRecordingLanguage"

    static var value: RecordingLanguage {
        get { Authentication.preferences.string(forKey: key).flatMap(RecordingLanguage.init(languageTag:)) ?? .german }
        set { Authentication.preferences.set(newValue.rawValue, forKey: key) }
    }
}
