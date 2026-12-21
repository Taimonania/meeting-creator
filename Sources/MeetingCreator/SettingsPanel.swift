import AppKit
import MeetingCore
import ServiceManagement
import Sparkle
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case app, accounts, recognition, meetings, mcp

    var title: String {
        switch self {
        case .recognition: "Erkennung"
        case .meetings: "Meetings"
        case .mcp: "CLI & MCP"
        case .app: "App"
        case .accounts: "Konten"
        }
    }
}

enum AppIdentity {
    static let bundleIdentifier = "com.taimonania.meetingcreator"
    static let installedExecutable = "/Applications/MeetingCreator.app/Contents/MacOS/meeting-creator"
    static var name: String {
        Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String
            ?? Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "MeetingCreator"
    }

    static let locale = Locale(identifier: "de_DE")

    static func dateStyle(timeZone: TimeZone = .autoupdatingCurrent) -> Date.FormatStyle {
        // The ISO calendar used for week arithmetic changes the localized date field order.
        Date.FormatStyle(locale: locale, calendar: Calendar(identifier: .gregorian), timeZone: timeZone)
    }

    static var timestampStyle: Date.FormatStyle {
        dateStyle().day().month(.abbreviated).year().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    }

    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–" }

    static var executable: String {
        Bundle.main.executableURL?.path ?? installedExecutable
    }

    static func mcpConfiguration(codex: Bool, fixture: Bool) -> String {
        let command = fixture ? installedExecutable : executable
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let path = (try? encoder.encode(command)).map { String(decoding: $0, as: UTF8.self) }
            ?? String(reflecting: command)
        let server = "meeting-creator"
        if codex {
            return """
            [mcp_servers.\(server)]
            command = \(path)
            args = ["mcp"]
            """
        }
        return """
        {
          "mcpServers": {
            "\(server)": {
              "command": \(path),
              "args": ["mcp"]
            }
          }
        }
        """
    }
}

struct AccountAvatar: View {
    let name: String?
    var badge = false
    var compact = false
    var tint: Color = .indigo

    private var initials: String {
        guard let name, !name.isEmpty else { return "?" }
        let parts = name.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "@" })
        return parts.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    var body: some View {
        let shape = Circle()
        Text(initials)
            .font(.system(size: compact ? 11 : 12, weight: .bold, design: .rounded))
            .foregroundStyle(name == nil ? Color(nsColor: .secondaryLabelColor) : .white)
            .frame(width: compact ? 28 : 34, height: compact ? 28 : 34)
            .background {
                if name != nil {
                    shape.fill(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .topLeading, endPoint: .bottomTrailing))
                } else {
                    shape.fill(.primary.opacity(0.10))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if badge {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 19, height: 19)
                        .background(.regularMaterial, in: Circle())
                        .overlay { Circle().strokeBorder(.primary.opacity(0.12)) }
                        .offset(x: 4, y: 3)
                }
            }
            .accessibilityHidden(true)
    }
}

struct SettingsPanel: View {
    @Bindable var model: MenuModel
    let updater: SPUStandardUpdaterController?
    @Binding var tab: SettingsTab
    @Binding var confirmingSignOut: Bool
    @FocusState private var cancelFocused: Bool

    @State private var selectedAccount: CachedAccountSelection?

    private struct AccountStatusRequest: Equatable {
        let accounts: [MeetingAccount]
        let opening: Int
        let restoring: Bool
        let generation: Int
    }

    private var inspectedAccount: MeetingAccount? {
        model.accounts.first { $0.selection == selectedAccount } ?? model.defaultAccount ?? model.accounts.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            accountStrip
            tabs
            VStack(alignment: .leading, spacing: 12) {
                switch tab {
                case .accounts:
                    accountSettings
                case .recognition:
                    RecognitionSettings(model: model)
                case .meetings:
                    Toggle(isOn: $model.recordNewMeetings) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Aufzeichnung automatisch starten").fontWeight(.semibold)
                            Text("Startwert für neue Meetings. Du kannst ihn am Aufzeichnungsstempel ändern.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("settings.record-default")
                    Picker("Sprache der Aufzeichnung", selection: $model.recordingLanguage) {
                        ForEach(Self.commonRecordingLanguages, id: \.self) { language in
                            Text(Self.languageName(language)).tag(language)
                        }
                        Divider()
                        ForEach(Self.otherRecordingLanguages, id: \.self) { language in
                            Text(Self.languageName(language)).tag(language)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("settings.recording-language")
                    Text("Gesprochene Sprache für die Transkription in Teams.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Divider()
                    Picker("Personensuche", selection: $model.directoryScope) {
                        ForEach(DirectoryScope.allCases, id: \.self) { scope in
                            Text(scope.label).tag(scope)
                        }
                    }
                    .accessibilityIdentifier("settings.directory-scope")
                    Divider()
                    timeBandSettings
                case .mcp:
                    ConnectionSettings(fixture: model.isFixture)
                case .app:
                    AboutApp()
                    LoginSettings(fixture: model.isFixture)
                    Divider()
                    Text("Updates").fontWeight(.semibold)
                    UpdateSettings(updater: updater, fixture: model.isFixture)
                }
            }
            .settingsCard()
        }
        .font(.system(size: 13))
        .task(id: AccountStatusRequest(accounts: model.accounts, opening: model.openCount,
                                       restoring: model.restoring, generation: model.accountGeneration)) {
            await model.refreshAccountSignInStatus()
        }
    }

    private static let commonRecordingLanguages: [RecordingLanguage] = [
        .german, .britishEnglish, .americanEnglish, .french, .spanish, .italian, .dutch, .polish, .turkish,
    ]
    private static let otherRecordingLanguages = RecordingLanguage.allCases
        .filter { !commonRecordingLanguages.contains($0) }
        .sorted { languageName($0).localizedStandardCompare(languageName($1)) == .orderedAscending }

    private static func languageName(_ language: RecordingLanguage) -> String {
        AppIdentity.locale.localizedString(forIdentifier: language.rawValue) ?? language.rawValue
    }

    private var timeBandSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Zeitband").fontWeight(.semibold)
            Text("Startausschnitt für neue Meetings. Im Zeitband kannst du zu früheren oder späteren Uhrzeiten wechseln.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Picker("Ab", selection: Binding(get: { model.timeBandViewport.start / 60 }, set: { hour in
                    model.timeBandViewport = TimeBandViewport(start: hour * 60, hours: model.timeBandViewport.hours)
                })) {
                    ForEach(0...(24 - model.timeBandViewport.hours), id: \.self) { hour in
                        Text(MeetingSentence.clock(hour * 60)).tag(hour)
                    }
                }
                .accessibilityIdentifier("settings.time-band-start")
                Picker("Länge", selection: Binding(get: { model.timeBandViewport.hours }, set: { hours in
                    model.timeBandViewport = TimeBandViewport(start: model.timeBandViewport.start, hours: hours)
                })) {
                    ForEach(TimeBandViewport.hoursRange, id: \.self) { hours in Text("\(hours) h").tag(hours) }
                }
                .accessibilityIdentifier("settings.time-band-hours")
            }
            .pickerStyle(.menu)
            .controlSize(.small)
        }
    }

    private var accountStrip: some View {
        HStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 8),
                                     count: max(1, min(5, model.accounts.count))),
                      alignment: .leading, spacing: 6) {
                ForEach(Array(model.accounts.enumerated()), id: \.element.selection) { index, account in
                    Button { inspect(account) } label: {
                        AccountAvatar(name: account.organization ?? account.username, compact: true, tint: avatarTint(index))
                            .overlay {
                                if account == model.defaultAccount {
                                    Circle().strokeBorder(Color.accentColor, lineWidth: 1.5).padding(-2)
                                }
                            }
                            .overlay(alignment: .bottomTrailing) {
                                if needsSignIn(account) {
                                    Image(systemName: "exclamationmark.circle.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.white, Color.orange)
                                        .background(.regularMaterial, in: Circle())
                                        .offset(x: 2, y: 1)
                                }
                            }
                            .padding(2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.accountLabel(account))
                    .accessibilityValue(accountStatus(account))
                    .accessibilityIdentifier("account.avatar.\(account.selection.accountID)")
                }
            }
            Spacer(minLength: 0)
            if let defaultAccount = model.defaultAccount {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Standard · \(defaultAccount.organization ?? defaultAccount.username)")
                        .truncationMode(.middle)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    if !model.accountsNeedingSignIn.isEmpty { signInWarning }
                }
                .frame(maxWidth: 142, alignment: .trailing)
                .accessibilityIdentifier("account.standard-sender")
            } else {
                Button {
                    tab = .accounts
                } label: {
                    if model.accountsNeedingSignIn.isEmpty {
                        Text(model.accounts.isEmpty ? "Nicht angemeldet" : "Standardabsender wählen")
                    } else { signInWarning }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityIdentifier("account.open-settings")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityIdentifier("settings.account-strip")
    }

    private var signInWarning: some View {
        Label {
            Text("Anmeldung nötig")
        } icon: {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.orange)
        }
        .font(.system(size: 11, weight: .semibold))
    }

    private var accountSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let account = inspectedAccount {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) { accountChoices(selected: account) }
                        .fixedSize(horizontal: true, vertical: false)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), spacing: 5)], alignment: .leading, spacing: 5) {
                        accountChoices(selected: account)
                    }
                }
                accountDetails(account)
            } else {
                Text("Nicht angemeldet").fontWeight(.semibold)
            }
            HStack(spacing: 7) {
                if model.accounts.isEmpty {
                    Button("Mit Microsoft anmelden") { Task { await model.signIn() } }
                        .accessibilityIdentifier("account.sign-in")
                } else {
                    Button("Konto hinzufügen …") { Task { await model.signIn(prompt: .selectAccount) } }
                        .accessibilityIdentifier("account.add")
                }
                Button("Mit Anmeldedaten …") { Task { await model.signIn(prompt: .login) } }
                    .accessibilityIdentifier("account.credentials")
            }
            .buttonStyle(SettingsActionStyle())
            .disabled(model.busy || model.restoring)
        }
    }

    private func accountChoices(selected account: MeetingAccount) -> some View {
        ForEach(Array(model.accounts.enumerated()), id: \.element.selection) { index, entry in
            Button { inspect(entry) } label: {
                HStack(spacing: 4) {
                    Circle().fill(avatarTint(index)).frame(width: 8, height: 8)
                    Text(entry.organization ?? entry.username).lineLimit(1).truncationMode(.middle)
                    if needsSignIn(entry) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.orange)
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 7).padding(.vertical, 5)
                .background(entry == account ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.accountLabel(entry))
            .accessibilityValue(accountStatus(entry))
            .accessibilityAddTraits(entry == account ? .isSelected : [])
            .accessibilityIdentifier("account.list.\(entry.selection.accountID)")
        }
    }

    private func accountDetails(_ account: MeetingAccount) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AccountAvatar(name: account.directoryName, tint: avatarTint(model.accounts.firstIndex(of: account) ?? 0))
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.directoryName).fontWeight(.semibold)
                    Text(model.accountLabel(account))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(2).textSelection(.enabled)
                        .accessibilityIdentifier("account.username")
                }
                Spacer(minLength: 0)
                if account == model.defaultAccount {
                    Text("Standard")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
            }
            if needsSignIn(account) {
                signInWarning
                    .accessibilityIdentifier("account.sign-in-required")
            }
            Text(Authentication.Configuration.usesCustomRegistration && !model.isFixture
                 ? "Microsoft 365 · Eigene Entra-Registrierung" : "Microsoft 365 · Standard-Registrierung")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .accessibilityIdentifier("account.registration")
            if confirmingSignOut {
                Text("Abmelden?").fontWeight(.semibold)
                Text("Dieses Konto steht auch in CLI und MCP nicht mehr zur Verfügung. Deine Vorlagen bleiben auf diesem Mac.")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("account.sign-out-warning")
                HStack(spacing: 7) {
                    Button("Abbrechen") { confirmingSignOut = false }
                        .buttonStyle(SettingsActionStyle())
                        .focused($cancelFocused)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("account.cancel-sign-out")
                    Button("Abmelden", role: .destructive) {
                        confirmingSignOut = false
                        Task { await model.signOut(account) }
                    }
                    .buttonStyle(SettingsActionStyle(emphasis: true))
                    .disabled(model.busy)
                    .accessibilityIdentifier("account.confirm-sign-out")
                }
                .onAppear { cancelFocused = true }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        defaultSenderAction(account)
                        signInActions(account)
                    }.fixedSize()
                    VStack(alignment: .leading, spacing: 6) {
                        defaultSenderAction(account)
                        HStack(spacing: 6) { signInActions(account) }
                    }
                }
                .disabled(model.busy || model.restoring)
            }
        }
        .settingsCard()
        .accessibilityIdentifier("settings.account-details")
    }

    @ViewBuilder
    private func defaultSenderAction(_ account: MeetingAccount) -> some View {
        if account != model.defaultAccount {
            Button("Als Standardabsender") { Task { await model.selectAccount(account) } }
                .buttonStyle(SettingsActionStyle())
                .disabled(needsSignIn(account))
                .accessibilityIdentifier("account.set-default")
        }
    }

    @ViewBuilder
    private func signInActions(_ account: MeetingAccount) -> some View {
        Button("Erneut anmelden …") { Task { await model.reauthenticate(account) } }
            .buttonStyle(SettingsActionStyle())
            .accessibilityIdentifier("account.sign-in-again")
        Button("Abmelden …") { confirmingSignOut = true }
            .buttonStyle(SettingsActionStyle(emphasis: true))
            .accessibilityIdentifier("account.sign-out")
    }

    private func inspect(_ account: MeetingAccount) {
        confirmingSignOut = false
        selectedAccount = account.selection
        tab = .accounts
    }

    private func needsSignIn(_ account: MeetingAccount) -> Bool {
        model.accountsNeedingSignIn.contains(account.selection)
    }

    private func accountStatus(_ account: MeetingAccount) -> String {
        [account == model.defaultAccount ? "Standardabsender" : nil,
         needsSignIn(account) ? "Erneut anmelden nötig" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func avatarTint(_ index: Int) -> Color {
        let palette: [Color] = [.indigo, .teal, .brown, .blue, .purple]
        return palette[index % palette.count]
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(SettingsTab.allCases, id: \.self) { item in
                Button {
                    if tab != item { confirmingSignOut = false }
                    tab = item
                } label: {
                    Text(item.title)
                        .font(.system(size: 12, weight: tab == item ? .semibold : .medium))
                        .foregroundStyle(tab == item ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(tab == item ? Color.accentColor : .clear).frame(height: 2)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
                .accessibilityIdentifier("settings.tab.\(item.rawValue)")
            }
        }
        .background(alignment: .bottom) { Rectangle().fill(.primary.opacity(0.13)).frame(height: 1) }
    }
}

struct SettingsActionStyle: ButtonStyle {
    var emphasis = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(emphasis ? Color.red : Color.primary)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background((emphasis ? Color.red : Color.primary).opacity(configuration.isPressed ? 0.16 : 0.07),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? 1 : 0.5)
    }
}

extension View {
    func settingsCard() -> some View {
        self.padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.09)).allowsHitTesting(false) }
    }
}

private struct UpdateSettings: View {
    let updater: SPUStandardUpdaterController?
    let fixture: Bool
    @State private var automatic = false
    @State private var automaticInstall = false
    @State private var canCheck = false
    @State private var checked: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let engine = updater?.updater {
                rows
                    .onReceive(engine.publisher(for: \.automaticallyChecksForUpdates)) { automatic = $0 }
                    .onReceive(engine.publisher(for: \.automaticallyDownloadsUpdates)) { automaticInstall = $0 }
                    .onReceive(engine.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
                    .onReceive(engine.publisher(for: \.lastUpdateCheckDate)) { checked = $0 }
            } else {
                rows
                    .onAppear {
                        if fixture {
                            automatic = true
                            automaticInstall = true
                            canCheck = true
                            checked = Date(timeIntervalSince1970: 1_798_033_200)
                        }
                    }
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Automatisch nach Updates suchen", isOn: Binding(get: { automatic }, set: {
                automatic = $0
                updater?.updater.automaticallyChecksForUpdates = $0
            }))
            .toggleStyle(.switch)
            .disabled(updater == nil && !fixture)
            .accessibilityIdentifier("settings.automatic-updates")
            Toggle("Updates automatisch installieren", isOn: Binding(get: { automaticInstall }, set: {
                automaticInstall = $0
                updater?.updater.automaticallyDownloadsUpdates = $0
            }))
            .toggleStyle(.switch)
            .disabled(!automatic || (updater == nil && !fixture))
            .accessibilityIdentifier("settings.automatic-install")
            Text(checked.map { "Zuletzt geprüft · \($0.formatted(AppIdentity.timestampStyle))" }
                 ?? "Zuletzt geprüft · Noch keine Prüfung")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.last-update-check")
            Button("Jetzt prüfen") {
                if let updater { updater.checkForUpdates(nil) }
                else if fixture { checked = .now }
            }
            .buttonStyle(SettingsActionStyle())
            .disabled(!canCheck)
            .accessibilityIdentifier("settings.check-for-updates")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private struct ConnectionSettings: View {
    let fixture: Bool
    @State private var codex = false
    @State private var copied = false

    var body: some View {
        let config = AppIdentity.mcpConfiguration(codex: codex, fixture: fixture)
        VStack(alignment: .leading, spacing: 10) {
            Text("CLI und MCP verwenden dieselbe ausführbare Datei.").font(.system(size: 12)).foregroundStyle(.secondary)
            Picker("Format", selection: $codex) {
                Text("JSON").tag(false)
                Text("Codex").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings.mcp-format")
            .onChange(of: codex) { copied = false }
            Text(config)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("settings.mcp-config")
            Button(copied ? "Kopiert" : "MCP-Config kopieren") {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(config, forType: .string)
            }
            .buttonStyle(SettingsActionStyle())
            .accessibilityIdentifier("settings.copy-mcp-config")
        }
    }
}

private struct AboutApp: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Über \(AppIdentity.name)").fontWeight(.semibold)
                Text("Version \(AppIdentity.version)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.version")
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityIdentifier("settings.about")
    }

    private var icon: NSImage {
        if colorScheme == .dark, let darkIcon = AppArtwork.image("AppIconDark", extension: "png") {
            return darkIcon
        }
        return NSApp.applicationIconImage
    }
}

private struct LoginSettings: View {
    let fixture: Bool
    @State private var status: SMAppService.Status = .notRegistered
    @State private var error: String?

    private var enabled: Bool { status == .enabled || status == .requiresApproval }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Beim Anmelden starten", isOn: Binding(get: { enabled }, set: { change($0) }))
                .toggleStyle(.switch)
                .accessibilityIdentifier("settings.start-at-login")
            if status == .requiresApproval {
                Text("Erlaube den Start in den Systemeinstellungen unter „Anmeldeobjekte“.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.login-approval")
            }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange)
                    .accessibilityIdentifier("settings.login-error")
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        if !fixture { status = SMAppService.mainApp.status }
    }

    private func change(_ on: Bool) {
        if fixture { status = on ? .enabled : .notRegistered; return }
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch { self.error = error.localizedDescription }
        refresh()
    }
}
