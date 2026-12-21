import AppKit
import MeetingCore
import ServiceManagement
import Sparkle
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case app, recognition, meetings, mcp

    var title: String {
        switch self {
        case .recognition: "Erkennung"
        case .meetings: "Meetings"
        case .mcp: "CLI & MCP"
        case .app: "App"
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
    var card = false

    private var initials: String {
        guard let name, !name.isEmpty else { return "?" }
        let parts = name.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "@" })
        return parts.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: card ? 10 : 24)
        Text(initials)
            .font(.system(size: card ? 23 : 12, weight: .bold, design: .rounded))
            .foregroundStyle(name == nil ? Color(nsColor: .secondaryLabelColor) : .white)
            .frame(width: card ? 58 : 34, height: card ? 68 : 34)
            .background {
                if name != nil {
                    shape.fill(LinearGradient(colors: [.indigo.opacity(0.75), .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            accountCard
            ForEach(model.accounts.filter { $0 != model.activeAccount }, id: \.selection) { account in
                cachedAccountCard(account)
            }
            if !model.accounts.isEmpty {
                HStack {
                    Button("Konto hinzufügen …") { Task { await model.signIn(prompt: .selectAccount) } }
                    Button("Mit Anmeldedaten …") { Task { await model.signIn(prompt: .login) } }
                }
                .buttonStyle(SettingsActionStyle())
                .disabled(model.busy || model.restoring)
            }
            tabs
            VStack(alignment: .leading, spacing: 12) {
                switch tab {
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

    private func cachedAccountCard(_ account: MeetingAccount) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Microsoft 365", systemImage: "person.crop.rectangle")
                .font(.system(size: 11, weight: .semibold))
            Text(model.accountLabel(account)).font(.system(size: 13, weight: .semibold))
                .textSelection(.enabled)
            HStack {
                Button("Konto verwenden") { Task { await model.selectAccount(account) } }
                Button("Entfernen …", role: .destructive) { accountToRemove = account }
            }
            .buttonStyle(SettingsActionStyle())
            .disabled(model.busy || model.restoring)
        }
        .settingsCard()
        .confirmationDialog("Microsoft-Konto aus MeetingCreator entfernen?",
            isPresented: Binding(get: { accountToRemove == account },
                                 set: { if !$0 { accountToRemove = nil } })) {
            Button("Entfernen", role: .destructive) { Task { await model.signOut(account) } }
        } message: {
            Text("Das Konto wird aus dem MeetingCreator-Cache entfernt. Lokale Vorlagen bleiben gespeichert.")
        }
    }

    @State private var accountToRemove: MeetingAccount?

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Microsoft 365").fontWeight(.semibold)
                Spacer()
                if !model.isFixture, let domain = model.username?.split(separator: "@").last { Text(domain).lineLimit(1) }
            }
            .font(.system(size: 11))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(LinearGradient(colors: [.indigo, .indigo.opacity(0.76)], startPoint: .leading, endPoint: .trailing))

            HStack(spacing: 14) {
                AccountAvatar(name: model.displayName ?? model.username, card: true)
                    .overlay(alignment: .bottom) {
                        if model.username != nil {
                            Label("GÜLTIG", systemImage: "checkmark")
                                .font(.system(size: 11, weight: .heavy, design: .rounded))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .fixedSize()
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.green, lineWidth: 1.5) }
                                .rotationEffect(.degrees(-11))
                                .offset(y: 4)
                                .accessibilityIdentifier("account.valid")
                        }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    if let username = model.username {
                        Text(model.displayName ?? username)
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(username).font(.system(size: 12)).foregroundStyle(.secondary)
                            .lineLimit(2).textSelection(.enabled)
                            .accessibilityIdentifier("account.username")
                        Text(Authentication.Configuration.usesCustomRegistration ? "Eigene Entra-Registrierung" : "Standard-Registrierung")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        Text("Nicht angemeldet").fontWeight(.semibold)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)

            Perforation()
                .stroke(.primary.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(height: 1)
                .padding(.horizontal, 14)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 10) {
                if model.username == nil {
                    Button("Mit Microsoft anmelden") { Task { await model.signIn() } }
                        .buttonStyle(SettingsActionStyle())
                        .disabled(model.busy || model.restoring)
                        .accessibilityIdentifier("account.sign-in")
                } else if confirmingSignOut {
                    Text("Abmelden?").fontWeight(.semibold)
                    Text("Dieses Konto steht auch in CLI und MCP nicht mehr zur Verfügung. Deine Vorlagen bleiben auf diesem Mac.")
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("account.sign-out-warning")
                    HStack(spacing: 8) {
                        Button("Abbrechen") { confirmingSignOut = false }
                            .buttonStyle(SettingsActionStyle())
                            .focused($cancelFocused)
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("account.cancel-sign-out")
                        Button("Abmelden", role: .destructive) {
                            confirmingSignOut = false
                            Task { await model.signOut() }
                        }
                        .buttonStyle(SettingsActionStyle(emphasis: true))
                        .disabled(model.busy)
                        .accessibilityIdentifier("account.confirm-sign-out")
                    }
                    .onAppear { cancelFocused = true }
                } else {
                    HStack(spacing: 8) {
                        Button("Erneut anmelden …") { Task { await model.signIn(prompt: .selectAccount) } }
                            .buttonStyle(SettingsActionStyle())
                            .accessibilityIdentifier("account.sign-in-again")
                        Button("Abmelden …") { confirmingSignOut = true }
                            .buttonStyle(SettingsActionStyle())
                            .accessibilityIdentifier("account.sign-out")
                    }
                    .disabled(model.busy)
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.account-card")
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(SettingsTab.allCases, id: \.self) { item in
                Button {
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

private struct Perforation: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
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
        Button {
            NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: icon])
        } label: {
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
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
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
