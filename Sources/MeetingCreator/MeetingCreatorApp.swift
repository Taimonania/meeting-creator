import AppKit
import MeetingCore
import Sparkle
import SwiftUI

@MainActor
final class MeetingCreatorApp: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model: MenuModel
    private let testOptions: UITestOptions?
    private let fixture: UITestFixture?
    private var screenshotSignal: DispatchSourceSignal?
    private let popover = NSPopover()
    private var statusItem: NSStatusItem!
    private var updater: SPUStandardUpdaterController?
    private lazy var automaticUpdates = AutomaticUpdates { [weak self] in
        guard let self else { return false }
        return !model.popoverIsOpen && !popover.isShown && !model.busy && !model.restoring
            && NSApp.modalWindow == nil && NSApp.keyWindow?.isVisible != true
    }
    private var navigationMonitor: Any?

    private init(testOptions: UITestOptions?, fixture: UITestFixture?) {
        self.testOptions = testOptions
        self.fixture = fixture
        model = MenuModel(fixture: fixture, signedOut: testOptions?.signedOut == true)
        if testOptions?.settingsTab != nil && testOptions?.verifyAccounts != true { model.page = .settings }
        else if testOptions?.showPresets == true { model.page = .presets }
        model.confirmingSignOut = testOptions?.confirmSignOut == true
        model.recognitionFixture = testOptions?.recognitionFixture
        if let jevCard = testOptions?.jevCard { model.useProviderFixture(jevCard) }
    }

    static func main() {
        let delegate = MeetingCreatorApp(testOptions: nil, fixture: nil)
        run(delegate)
    }

    static func main(testOptions: UITestOptions) throws {
        if testOptions.verifyAccounts || testOptions.verifyAccountSettings {
            let delegate = MeetingCreatorApp(testOptions: testOptions, fixture: nil)
            run(delegate)
            return
        }
        let fixture = try UITestFixture(filled: testOptions.filled, presetFixture: testOptions.presetFixture,
                                       timeFixture: testOptions.timeFixture)
        let delegate = MeetingCreatorApp(testOptions: testOptions, fixture: fixture)
        run(delegate)
    }

    private static func run(_ delegate: MeetingCreatorApp) {
        let app = NSApplication.shared
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if testOptions == nil && !Authentication.usesAccountFixture && ApplicationMigration.renameBundleIfNeeded(resume: { [weak self] in
            self?.start()
        }) { return }
        start()
    }

    private func start() {
        if testOptions == nil && !Authentication.usesAccountFixture {
            do {
                try LocalStore.removeLegacyDismissals()
            } catch {
                NSLog("Could not remove legacy dismissal data: %@", error.localizedDescription)
            }
            if Bundle.main.infoDictionary?["SUFeedURL"] != nil {
                updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: automaticUpdates, userDriverDelegate: nil)
            }
        }

        NSApp.mainMenu = Self.editMenu()
        // Own the popover size so it can shrink when the visible SwiftUI content changes.
        updatePopoverHeight(on: NSScreen.main)
        let timeBandFixture = testOptions?.verifyTimeTabs == true ? TimeBandFixtureState() : nil
        let panel = MenuPanel(model: model, updater: updater, options: testOptions)
            .environment(\.locale, AppIdentity.locale)
            .environment(\.timeBandFixture, timeBandFixture)
            .frame(width: MenuPanel.width)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] height in
                self?.popover.contentSize = NSSize(width: MenuPanel.width, height: height.rounded(.up))
            }
            .frame(maxWidth: .infinity, alignment: .center)
        let host = NSHostingController(rootView: panel)
        let size = host.sizeThatFits(in: CGSize(width: MenuPanel.width, height: CGFloat.greatestFiniteMagnitude))
        if let options = testOptions, options.snapshotOnly || options.verifyAccounts || options.verifyAccountSettings || options.verifyEditShortcuts || options.verifyBackNavigation || options.verifyTimeTabs || options.verifyAutomaticUpdateIdle {
            let frame = NSRect(origin: .zero, size: size)
            let keyboardFixture = options.activeSnapshot || options.verifyAccounts || options.verifyAccountSettings || options.verifyEditShortcuts ||
                options.verifyBackNavigation || options.verifyTimeTabs
            let style: NSWindow.StyleMask = keyboardFixture ? [.titled, .nonactivatingPanel] : .borderless
            let backingWindow = FixtureWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
            backingWindow.contentViewController = host
            backingWindow.setContentSize(size)
            host.view.frame = frame
            // A hidden non-activating panel can become key for keyboard tests and native control rendering.
            if keyboardFixture {
                backingWindow.alphaValue = 0
                if options.verifyTimeTabs { backingWindow.hidesOnDeactivate = false }
                backingWindow.orderBack(nil)
                backingWindow.makeKey()
                model.popoverIsOpen = true
            }
            if options.verifyBackNavigation {
                monitorNavigation { [weak backingWindow] in backingWindow }
            }
            Task {
                do {
                    if options.verifyAutomaticUpdateIdle {
                        try await UITestOptions.verifyAutomaticUpdateIdle()
                    }
                    if options.verifyEditShortcuts {
                        try await Task.sleep(for: .milliseconds(150))
                        try await UITestOptions.verifyEditShortcuts(in: backingWindow, view: host.view,
                                                                    presets: options.showPresets, model: model)
                    }
                    if options.verifyBackNavigation {
                        try await UITestOptions.verifyBackNavigation(in: backingWindow, model: model)
                    }
                    if let timeBandFixture {
                        try await UITestOptions.verifyTimeTabs(in: backingWindow, view: host.view, fixture: timeBandFixture)
                    }
                    #if DEBUG
                    if options.verifyAccountSettings {
                        try await UITestOptions.verifyAccountSettings(in: host.view, model: model,
                            screenshot: options.screenshot) {
                            let measured = host.sizeThatFits(in: CGSize(width: MenuPanel.width, height: CGFloat.greatestFiniteMagnitude))
                            backingWindow.setContentSize(measured)
                            host.view.frame.size = measured
                            host.view.layoutSubtreeIfNeeded()
                        }
                        NSApp.terminate(nil)
                        return
                    }
                    if options.verifyAccounts {
                        try await UITestOptions.verifyAccountFlow(in: backingWindow, view: host.view,
                            model: model, screenshot: options.screenshot) {
                            let measured = host.sizeThatFits(in: CGSize(width: MenuPanel.width, height: CGFloat.greatestFiniteMagnitude))
                            backingWindow.setContentSize(measured)
                            host.view.frame.size = measured
                        }
                        NSApp.terminate(nil)
                        return
                    }
                    #endif
                    if let file = options.screenshot {
                        if options.activeSnapshot {
                            try await Task.sleep(for: .milliseconds(150))
                            guard backingWindow.isKeyWindow else {
                                throw MeetingError.message("The fixture window could not become key for the snapshot.")
                            }
                        }
                        let measured = host.sizeThatFits(in: CGSize(width: MenuPanel.width, height: CGFloat.greatestFiniteMagnitude))
                        backingWindow.setContentSize(measured)
                        try UITestOptions.capture(host.view, to: file)
                    }
                    NSApp.terminate(nil)
                } catch {
                    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                    if let fixture = self.fixture { try? FileManager.default.removeItem(at: fixture.directory) }
                    exit(EXIT_FAILURE)
                }
            }
            return
        }
        if testOptions != nil {
            popover.behavior = .applicationDefined
            popover.animates = false
        } else {
            popover.behavior = .transient
        }
        popover.delegate = self
        popover.hasFullSizeContent = true
        popover.contentViewController = host
        popover.contentSize = size
        monitorNavigation { [weak self] in
            guard let self, self.popover.isShown else { return nil }
            return self.popover.contentViewController?.view.window
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if testOptions == nil && !Authentication.usesAccountFixture { statusItem.autosaveName = "MeetingBar" }
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.image = AppArtwork.statusIcon
        statusItem.button?.setAccessibilityIdentifier("app.status")

        if testOptions != nil {
            if testOptions?.screenshot != nil {
                signal(SIGUSR1, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
                source.setEventHandler { [weak self] in self?.capturePopover() }
                source.resume()
                screenshotSignal = source
            }
            DispatchQueue.main.async { [weak self] in self?.togglePopover() }
        }
    }

    static func editMenu() -> NSMenu {
        let main = NSMenu()
        let application = NSMenuItem()
        let applicationMenu = NSMenu()
        applicationMenu.addItem(withTitle: "\(AppIdentity.name) beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        application.submenu = applicationMenu
        main.addItem(application)

        let item = NSMenuItem()
        let edit = NSMenu(title: "Bearbeiten")
        edit.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        item.submenu = edit
        main.addItem(item)
        return main
    }

    private func monitorNavigation(in window: @escaping () -> NSWindow?) {
        navigationMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let target = window() else { return event }
            return self.handleNavigation(event, in: target)
        }
    }

    private func handleNavigation(_ event: NSEvent, in window: NSWindow) -> NSEvent? {
        guard model.page != .meeting, NSApp.modalWindow == nil,
              event.window === window || (event.window == nil && NSApp.keyWindow === window) else { return event }

        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let escape = event.keyCode == 53 && modifiers.isEmpty
        let back = (modifiers == .command && event.charactersIgnoringModifiers == "[")
            || (modifiers.contains(.command) && !modifiers.contains(.control) && event.characters == "[")
        guard escape || back else { return event }
        // Handle Escape before AppKit dismisses the transient popover itself.
        if escape && model.confirmingSignOut { model.confirmingSignOut = false }
        else {
            model.confirmingSignOut = false
            model.page = .meeting
        }
        return nil
    }

    func popoverDidClose(_ notification: Notification) {
        automaticUpdates.noteActivity()
        model.popoverIsOpen = false
        model.confirmingSignOut = false
        model.created = nil
    }

    func popoverDidShow(_ notification: Notification) {
        model.warmRecognition()
        capturePopover()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stopRecognition()
        if let navigationMonitor { NSEvent.removeMonitor(navigationMonitor) }
        if let fixture { try? FileManager.default.removeItem(at: fixture.directory) }
    }

    private func capturePopover() {
        guard let file = testOptions?.screenshot, let view = popover.contentViewController?.view, popover.isShown else {
            return
        }
        do { try UITestOptions.capture(view, to: file) }
        catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)) }
    }

    private func updatePopoverHeight(on screen: NSScreen?) {
        if let screen { model.popoverMaxHeight = screen.visibleFrame.height - 36 }
    }

    @objc private func togglePopover() {
        guard !automaticUpdates.isInstalling, let button = statusItem.button else { return }
        automaticUpdates.noteActivity()
        if popover.isShown {
            popover.performClose(nil)
        } else {
            updatePopoverHeight(on: button.window?.screen ?? NSScreen.main)
            model.openCount += 1
            model.popoverIsOpen = true
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

private final class FixtureWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct MenuPanel: View {
    static let width: CGFloat = 440

    @Bindable var model: MenuModel
    let updater: SPUStandardUpdaterController?
    let sentenceFixture: SentenceFixture?
    let attendeeFixture: AttendeeSummaryFixture?
    @State private var tab: SettingsTab
    @State private var contentHeight: CGFloat?
    @State private var footerHeight: CGFloat = 58
    @State private var backHovered = false

    init(model: MenuModel, updater: SPUStandardUpdaterController?, options: UITestOptions?) {
        self.model = model
        self.updater = updater
        sentenceFixture = options?.sentenceFixture
        attendeeFixture = options?.attendeeFixture
        _tab = State(initialValue: options?.settingsTab ?? .app)
    }

    private var page: MenuPage { model.page }

    var body: some View {
        let room = max(1, model.popoverMaxHeight - (page == .settings ? footerHeight : 0))
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                content
                    .frame(maxWidth: .infinity, alignment: .center)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0.rounded(.up) }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .scrollDisabled(contentHeight.map { $0 <= room } ?? true)
            .frame(width: Self.width, height: min(room, contentHeight ?? room))
            .clipped()
            if page == .settings {
                quitFooter
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { footerHeight = $0 }
            }
        }
        .onChange(of: page) { backHovered = false }
    }

    private var header: some View {
        HStack(spacing: 9) {
            if page != .meeting {
                Button { navigate(.meeting) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        Text(page == .settings ? "Einstellungen" : "Einladungsvorlagen")
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 7)
                    .background(backHovered ? Color.primary.opacity(0.08) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .onHover { backHovered = $0 }
                .accessibilityLabel(page == .settings ? "Einstellungen, zurück" : "Einladungsvorlagen, zurück")
                .accessibilityIdentifier("navigation.new-meeting")
            } else {
                Text(model.username == nil ? AppIdentity.name : "Neues Meeting")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if model.username != nil {
                Button { navigate(.presets) } label: {
                    HStack(spacing: 6) {
                        if let preset = model.presets.first { InviteAvatars(people: preset.people) }
                        Text("Vorlagen").font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(page == .presets ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.07), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("navigation.invite-presets")
            }
            Button { navigate(.settings) } label: {
                AccountAvatar(name: model.displayName ?? model.username, badge: true)
                    .padding(.trailing, 4).padding(.bottom, 3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Einstellungen und Konto")
            .accessibilityLabel("Einstellungen und Konto")
            .accessibilityIdentifier("settings.open")
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            ZStack(alignment: .topLeading) {
                if model.username != nil {
                    CreatePanel(model: model, sentenceFixture: sentenceFixture, attendeeFixture: attendeeFixture)
                        .frame(height: page == .meeting ? nil : 0)
                        .clipped()
                        .opacity(page == .meeting ? 1 : 0)
                        .allowsHitTesting(page == .meeting)
                        .accessibilityHidden(page != .meeting)
                        .disabled(page != .meeting)
                }
                if page == .settings {
                    SettingsPanel(model: model, updater: updater, tab: $tab, confirmingSignOut: $model.confirmingSignOut)
                } else if page == .presets, model.username != nil {
                    PresetsPanel(model: model)
                } else if model.username == nil {
                    if model.restoring {
                        ProgressView("Microsoft-Anmeldung wird geprüft …").controlSize(.small)
                    } else {
                        if !model.accounts.isEmpty {
                            SenderMenu(model: model, selected: model.activeAccount) { account in Task { await model.selectAccount(account) } }
                        }
                        Button("Mit Microsoft anmelden") { Task { await model.signIn() } }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("account.sign-in")
                            .disabled(model.busy)
                    }
                }
            }
            if let notice = model.notice, model.username == nil || page != .meeting {
                Text(notice).font(.system(size: 12)).textSelection(.enabled)
                    .accessibilityIdentifier("app.notice")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .onChange(of: model.accountGeneration) {
            if model.username == nil && page == .presets { navigate(.meeting) }
        }
    }

    private var quitFooter: some View {
        VStack(spacing: 0) {
            Divider()
            Button { NSApp.terminate(nil) } label: {
                HStack {
                    Label("Beenden", systemImage: "power")
                    Spacer()
                    Text("⌘Q").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SettingsActionStyle())
            .accessibilityIdentifier("settings.quit")
            .padding(.horizontal, 16).padding(.vertical, 9)
        }
        .background(.regularMaterial)
    }

    private func navigate(_ destination: MenuPage) {
        model.confirmingSignOut = false
        model.page = destination
    }
}
