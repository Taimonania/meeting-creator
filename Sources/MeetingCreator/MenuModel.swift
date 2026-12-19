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
    var username: String?
    var displayName: String?
    var restoring = true
    var presets: [Preset] = []
    var notice: String?
    var created: CreatedMeeting?
    var pending: RecordingPending?
    var busy = false
    private(set) var accountGeneration = 0
    private var auth: Authentication?
    private let fixture: UITestFixture?
    private static let recordingDefaultKey = "RecordNewMeetings"
    var recordNewMeetings = true {
        didSet {
            if fixture == nil { UserDefaults.standard.set(recordNewMeetings, forKey: Self.recordingDefaultKey) }
        }
    }
    private static let timeBandStartKey = "TimeBandStart"
    private static let timeBandHoursKey = "TimeBandHours"
    var timeBandViewport = TimeBandViewport.standard {
        didSet {
            guard fixture == nil else { return }
            UserDefaults.standard.set(timeBandViewport.start, forKey: Self.timeBandStartKey)
            UserDefaults.standard.set(timeBandViewport.hours, forKey: Self.timeBandHoursKey)
        }
    }
    var isFixture: Bool { fixture != nil }
    var recognitionOptions = RecognitionOptions() {
        didSet {
            guard fixture == nil else { return }
            RecognitionPreferences.options = recognitionOptions
            if recognitionOptions.claudeEnabled { showClaudeOffer = false }
            if oldValue.claudeEnabled != recognitionOptions.claudeEnabled ||
                oldValue.claudeOverride != recognitionOptions.claudeOverride {
                claudeReady = false
                discoverInBackground()
            }
        }
    }
    private(set) var claudeExecutable: URL?
    private var claudeReady = false
    private var discovery: Task<Void, Never>?
    private var anthropicKey: String?
    var showClaudeOffer = false
    var hasAnthropicKey: Bool { anthropicKey != nil }

    var claudeStatus: String {
        if claudeExecutable == nil { return "Status: nicht gefunden" }
        if !recognitionOptions.claudeEnabled { return "Status: deaktiviert" }
        if discovery != nil { return "Status: prüft Anmeldung …" }
        return claudeReady ? "Status: bereit" : "Status: nicht angemeldet"
    }

    func recognition(preferred: SentenceProvider? = nil) -> SentenceRecognition {
        if fixture != nil {
            return SentenceRecognition(preferred: preferred ?? recognitionOptions.preferred, claude: nil, apiKey: nil,
                                       appleAvailable: false)
        }
        return recognitionOptions.recognition(claude: claudeReady ? claudeExecutable : nil,
                                              apiKey: anthropicKey, preferred: preferred)
    }

    var recognitionLabel: String {
        switch recognition().provider {
        case .claudeCode: "Erkennung: Claude Code (\(recognitionOptions.claudeModel.label))"
        case .anthropic: "Erkennung: Anthropic API (\(recognitionOptions.apiModel.label))"
        case let provider?: "Erkennung: \(provider.label)"
        case nil: "Erkennung: Anbieter nicht verfügbar"
        }
    }

    func waitForRecognition() async { await discovery?.value }

    private func discoverInBackground() {
        discovery?.cancel()
        discovery = Task { [weak self] in
            await self?.discoverRecognition()
            if !Task.isCancelled { self?.discovery = nil }
        }
    }

    func discoverRecognition() async {
        guard fixture == nil else { return }
        let override = recognitionOptions.claudeOverride
        let enabled = recognitionOptions.claudeEnabled
        let executable = await SentenceRecognition.findClaude(override: override)
        var ready = false
        if enabled, !Task.isCancelled, let executable { ready = await SentenceRecognition.hasClaudeSubscription(executable) }
        guard !Task.isCancelled, override == recognitionOptions.claudeOverride,
              enabled == recognitionOptions.claudeEnabled else { return }
        claudeExecutable = executable
        claudeReady = ready
        if !enabled && executable != nil && !RecognitionPreferences.showedClaudeOffer { showClaudeOffer = true }
    }

    func markClaudeOfferSeen() { RecognitionPreferences.showedClaudeOffer = true }

    func refreshAnthropicKey() throws {
        guard fixture == nil else { return }
        anthropicKey = try RecognitionPreferences.readKey()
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
                username = fixture.session.username
                displayName = "Alex Beispiel"
                do { presets = try fixture.session.store.presets() }
                catch { notice = error.localizedDescription }
            }
            return
        }
        recordNewMeetings = UserDefaults.standard.object(forKey: Self.recordingDefaultKey) as? Bool ?? true
        let defaults = UserDefaults.standard
        timeBandViewport = TimeBandViewport(start: defaults.object(forKey: Self.timeBandStartKey) as? Int ?? TimeBandViewport.standard.start,
                                            hours: defaults.object(forKey: Self.timeBandHoursKey) as? Int ?? TimeBandViewport.standard.hours)
        recognitionOptions = RecognitionPreferences.options
        try? refreshAnthropicKey()
        discoverInBackground()
        do {
            auth = try Authentication()
        } catch { notice = Authentication.message(error) }
        Task { [weak self] in
            await self?.restoreSession()
        }
    }

    private func restoreSession() async {
        defer { restoring = false }
        do {
            accounts = try auth?.accounts() ?? []
            guard let auth else { return }
            let authenticated = try await auth.session(remember: true)
            try apply(authenticated)
        } catch { /* Leave the account picker and sign-in available. */ }
    }

    private func apply(_ authenticated: Session) throws {
        activeAccount = authenticated.account
        username = authenticated.username
        displayName = auth?.displayName
        presets = try authenticated.store.presets()
    }

    private func session() async throws -> Session {
        try Task.checkCancellation()
        if let fixture {
            guard username != nil else { throw MeetingError.message("Sign in to the fixture account first.") }
            return fixture.session
        }
        guard let auth, let activeAccount else { throw MeetingError.message("Choose a Microsoft account first.") }
        let current = accountGeneration
        do {
            let authenticated = try await auth.session(account: activeAccount)
            guard current == accountGeneration else { throw CancellationError() }
            try Task.checkCancellation()
            return authenticated
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if current == accountGeneration {
                username = nil
                displayName = nil
                self.activeAccount = nil
                resetAccountState()
            }
            throw error
        }
    }

    func signIn(prompt: AccountPrompt? = nil) async {
        await action {
            if let fixture {
                resetAccountState()
                username = fixture.session.username
                displayName = "Alex Beispiel"
                presets = try fixture.session.store.presets()
                return
            }
            if auth == nil { auth = try Authentication() }
            guard let auth else { return }
            let authenticated = try await auth.signIn(prompt: prompt ?? (accounts.isEmpty ? .standard : .selectAccount))
            resetAccountState()
            try apply(authenticated)
            accounts = try auth.accounts()
        }
    }

    func selectAccount(_ account: MeetingAccount) async {
        guard account != activeAccount else { return }
        await action {
            guard let auth else { return }
            let authenticated = try await auth.session(account: account, remember: true)
            resetAccountState()
            try apply(authenticated)
        }
    }

    func signOut(_ account: MeetingAccount? = nil) async {
        await action {
            let target = account ?? activeAccount
            if let target { try auth?.remove(target) }
            if target?.selection.accountID == activeAccount?.selection.accountID {
                username = nil
                displayName = nil
                activeAccount = nil
                resetAccountState()
            }
            accounts = try auth?.accounts() ?? []
        }
    }

    func accountLabel(_ account: MeetingAccount) -> String {
        if accounts.filter({ $0.username == account.username }).count > 1 {
            return "\(account.username) · \(account.selection.tenantID.uuidString.prefix(8))"
        }
        return account.username
    }

    private func resetAccountState() {
        accountGeneration += 1
        confirmingSignOut = false
        presets = []
        created = nil
        pending = nil
    }

    func search(_ query: String) async throws -> [Person] {
        try await session().service.search(query)
    }

    func sentenceSession() async throws -> Session {
        try await session()
    }

    func busyTimes(in week: DateInterval) async throws -> [CalendarBusyTime] {
        try await session().service.busyTimes(in: week)
    }

    func create(_ draft: MeetingDraft) async {
        await action {
            created = nil
            pending = nil
            do { created = try await session().create(draft) }
            catch let failure as RecordingPending {
                pending = failure
                notice = failure.reason
            }
        }
    }

    func retryRecording() async {
        guard let pending else { return }
        await action {
            created = try await session().service.retryRecording(pending)
            self.pending = nil
        }
    }

    func savePreset(_ preset: Preset, replacing id: String?) async {
        await action {
            let store = try await session().store
            try store.savePreset(preset, replacing: id)
            presets = try store.presets()
        }
    }

    func deletePreset(_ preset: Preset) async {
        await action {
            let store = try await session().store
            try store.deletePreset(preset.id)
            presets = try store.presets()
        }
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
