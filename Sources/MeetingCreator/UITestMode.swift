import AppKit
import MeetingCore
import SwiftUI

@MainActor
final class TimeBandFixtureState {
    var directoryResultIDs: Set<String> = []
}

private struct TimeBandFixtureKey: EnvironmentKey {
    static let defaultValue: TimeBandFixtureState? = nil
}

extension EnvironmentValues {
    var timeBandFixture: TimeBandFixtureState? {
        get { self[TimeBandFixtureKey.self] }
        set { self[TimeBandFixtureKey.self] = newValue }
    }
}

enum PresetFixture: String {
    case empty, expanded, many, conflict

    var openPreset: String? {
        switch self {
        case .empty: nil
        case .expanded: "Team Alle"
        case .many: "Alle Standorte"
        case .conflict: "Studio team"
        }
    }
}

enum TimeFixture: String, CaseIterable {
    case normal, dragging, edited, overlap, invalid
    case longTitle = "long-title"
    case eightHourAxis = "eight-hour-axis"
    case shiftedAxis = "shifted-axis"

    var axisViewport: TimeBandViewport? {
        switch self {
        case .eightHourAxis: TimeBandViewport(start: 360, hours: 8)
        case .shiftedAxis: TimeBandViewport.standard.shifted(by: -30)
        default: nil
        }
    }
}

enum SentenceFixture: String, CaseIterable {
    case one = "1", four = "4", six = "6"

    var text: String {
        let start = "Sprint Review morgen um 10 Uhr mit Team Alle."
        switch self {
        case .one: return "Sprint Review morgen 10 Uhr mit Team Alle"
        case .four:
            return start + " Wir zeigen die Demo, besprechen offene Fragen und planen gemeinsam die nächsten Schritte für die kommende Woche."
        case .six:
            return SentenceFixture.four.text + " Bitte bringt zur Vorbereitung zwei Vorschläge mit. Zum Schluss verteilen wir die offenen Aufgaben und halten die nächsten Termine fest."
        }
    }
}

enum AttendeeSummaryFixture: String {
    case people, group, overflow

    func selection(group: Preset?) -> PeopleSelection {
        let individuals = [
            Person(name: "Mira Stein", email: "mira@example.invalid"),
            Person(name: "Nuri Yılmaz", email: "nuri@example.invalid"),
            Person(name: "pat@example.invalid", email: "pat@example.invalid"),
        ]
        switch self {
        case .people:
            return PeopleSelection(Array(individuals.prefix(2)))
        case .group:
            var selection = PeopleSelection(individuals)
            if let group {
                selection.add(.preset(group))
                if let excluded = group.people.first(where: { $0.name.hasPrefix("Jonas") }) {
                    selection.setExcluded(excluded, true)
                }
            }
            return selection
        case .overflow:
            let names = ["Nora Schmid", "Elisa Brandt", "Paula Frank", "Lena Wolf", "Tarek Stahl", "Amira Keller",
                         "Emily Jung", "Hannah Voss", "Sofia Martin", "Leonie Dorn", "Malik Rose", "Fiona Fuchs",
                         "Laura Falk", "Freya Blum", "Aylin Neumann", "Jana Baum", "Yara König", "Ilja Winter"]
            return PeopleSelection(individuals + names.enumerated().map { index, name in
                Person(name: name, email: "guest-\(index)@example.invalid")
            })
        }
    }
}

struct UITestOptions {
    var sentenceFixture: SentenceFixture?
    var attendeeFixture: AttendeeSummaryFixture?
    var recognitionFixture: RecognitionFixture.Mode?
    var jevCard: RecognitionFixture.JevCard?
    var timeFixture: TimeFixture?
    var presetFixture: PresetFixture?
    var filled = false
    var signedOut = false
    var showPresets = false
    var settingsTab: SettingsTab?
    var confirmSignOut = false
    var snapshotOnly = false
    var activeSnapshot = false
    var verifyAccounts = false
    var verifyAccountSettings = false
    var verifyTimeTabs = false
    var verifyEditShortcuts = false
    var verifyAutomaticUpdateIdle = false
    var verifyBackNavigation = false
    var screenshot: URL?

    @MainActor
    init(arguments: ArraySlice<String>) throws {
        var arguments = arguments
        while let option = arguments.popFirst() {
            switch option {
            case "--ui-test-attendee-summary":
                guard let value = arguments.popFirst(), let mode = AttendeeSummaryFixture(rawValue: value) else {
                    throw MeetingError.message("Choose people, group or overflow for --ui-test-attendee-summary.")
                }
                attendeeFixture = mode
                filled = true
            case "--ui-test-jev-card":
                guard let value = arguments.popFirst(), let mode = RecognitionFixture.JevCard(rawValue: value) else {
                    throw MeetingError.message("Choose empty, saved, checking, connected or failed for --ui-test-jev-card.")
                }
                jevCard = mode
            case "--ui-test-analysis":
                guard let value = arguments.popFirst(), let mode = RecognitionFixture.Mode(rawValue: value) else {
                    throw MeetingError.message("Choose \(RecognitionFixture.Mode.allCases.map(\.rawValue).joined(separator: ", ")) for --ui-test-analysis.")
                }
                recognitionFixture = mode
                filled = true
            case "--ui-test-sentence-lines":
                guard let value = arguments.popFirst(), let fixture = SentenceFixture(rawValue: value) else {
                    throw MeetingError.message("Choose 1, 4, or 6 for --ui-test-sentence-lines.")
                }
                sentenceFixture = fixture
                timeFixture = .normal
                filled = true
            case "--ui-test-times":
                guard let value = arguments.popFirst(), let fixture = TimeFixture(rawValue: value) else {
                    throw MeetingError.message("Choose \(TimeFixture.allCases.map(\.rawValue).joined(separator: ", ")) for --ui-test-times.")
                }
                timeFixture = fixture
                filled = true
                showPresets = false
            #if DEBUG
            case "--ui-test-account-settings":
                guard Authentication.usesAccountFixture else { throw MeetingError.message("The settings test requires --account-fixture.") }
                verifyAccountSettings = true
                settingsTab = .app
            case "--ui-test-accounts":
                guard Authentication.usesAccountFixture else { throw MeetingError.message("The account UI test requires --account-fixture.") }
                verifyAccounts = true
                settingsTab = .meetings
            #endif
            case "--ui-test-time-tabs":
                verifyTimeTabs = true
                filled = true
                timeFixture = .normal
                showPresets = false
            case "--ui-test-automatic-update-idle":
                verifyAutomaticUpdateIdle = true
            case "--ui-test-edit-shortcuts":
                verifyEditShortcuts = true
                filled = true
                timeFixture = .normal
            case "--ui-test-settings":
                guard let value = arguments.popFirst(), let tab = SettingsTab(rawValue: value) else {
                    throw MeetingError.message("Choose app, accounts, recognition, meetings or mcp for --ui-test-settings.")
                }
                settingsTab = tab
            case "--ui-test-sign-out-confirmation":
                settingsTab = .accounts
                confirmSignOut = true
            case "--ui-test-back-navigation":
                verifyBackNavigation = true
            case "--ui-test-filled":
                filled = true
            case "--ui-test-signed-out":
                signedOut = true
            case "--ui-test-page":
                switch arguments.popFirst() {
                case "new-meeting": showPresets = false
                case "invite-presets": showPresets = true
                default: throw MeetingError.message("Choose new-meeting or invite-presets for --ui-test-page.")
                }
            case "--ui-test-presets":
                guard let value = arguments.popFirst(), let fixture = PresetFixture(rawValue: value) else {
                    throw MeetingError.message("Choose empty, expanded, many, or conflict for --ui-test-presets.")
                }
                presetFixture = fixture
                showPresets = true
            case "--ui-test-snapshot-only":
                snapshotOnly = true
            case "--ui-test-active-snapshot":
                snapshotOnly = true
                activeSnapshot = true
            case "--screenshot":
                guard let path = arguments.popFirst(), !path.isEmpty else {
                    throw MeetingError.message("Provide a PNG path for --screenshot.")
                }
                screenshot = URL(fileURLWithPath: path)
            default:
                throw MeetingError.message("Unknown UI test argument: \(option)")
            }
        }
        if snapshotOnly && screenshot == nil {
            throw MeetingError.message("Provide --screenshot with a snapshot option.")
        }
    }

    @MainActor
    static func verifyAutomaticUpdateIdle() async throws {
        var popoverOpen = true
        var automaticInstall = true
        var installedAt: ContinuousClock.Instant?
        let idleDelay = Duration.milliseconds(120)
        let updates = AutomaticUpdates(idleDelay: idleDelay, retryInterval: .milliseconds(10)) { !popoverOpen }
        updates.installWhenIdle(allowed: { automaticInstall }, install: { installedAt = .now })

        try await Task.sleep(for: idleDelay + .milliseconds(30))
        guard installedAt == nil else { throw MeetingError.message("An update interrupted an open popover.") }

        popoverOpen = false
        automaticInstall = false
        updates.noteActivity()
        try await Task.sleep(for: idleDelay + .milliseconds(30))
        guard installedAt == nil else { throw MeetingError.message("An update ignored the automatic install switch.") }

        automaticInstall = true
        let closedAt = ContinuousClock.now
        updates.noteActivity()
        let deadline = closedAt + .seconds(2)
        while installedAt == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let installedAt, updates.isInstalling, closedAt.duration(to: installedAt) >= idleDelay else {
            throw MeetingError.message("The update should install after the closed popover's idle delay.")
        }
        print("Automatic installation waits for an enabled switch, a closed popover, and the full idle delay.")
    }

    @MainActor
    private static func waitForTimeFixture(_ message: @autoclosure () -> String,
                                           until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw MeetingError.message(message()) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    static func verifyTimeTabs(in window: NSWindow, view: NSView, fixture: TimeBandFixtureState) async throws {
        let startID = "time.input.start"
        let endID = "time.input.end"
        let durationID = "time.input.duration"
        let tokenID = "attendees.search"

        // Let SwiftUI install its key-view proxies before asking AppKit to traverse them.
        try await waitForTimeFixture("The time flag did not become ready in the fixture window.") {
            guard window.isKeyWindow, let sentence = sentenceField(in: view),
                  window.firstResponder === sentence.editor,
                  let start = view.inputField(identifiedBy: startID) else { return false }
            return start.previousValidKeyView != nil && [endID, durationID, tokenID].allSatisfy {
                view.inputField(identifiedBy: $0) != nil
            }
        }
        guard let start = view.inputField(identifiedBy: startID),
              let end = view.inputField(identifiedBy: endID),
              let duration = view.inputField(identifiedBy: durationID),
              let token = view.inputField(identifiedBy: tokenID),
              let preceding = start.previousValidKeyView,
              let sentence = sentenceField(in: view)?.editor else {
            throw MeetingError.message("The invitation did not expose the time flag and attendee fields.")
        }

        func focused(_ target: NSView) -> Bool {
            if window.firstResponder === target { return true }
            guard let editor = (target as? NSControl)?.currentEditor() else { return false }
            return window.firstResponder === editor
        }

        func fullySelected(_ field: NSTextField) -> Bool {
            guard let editor = field.currentEditor() as? NSTextView else { return false }
            return editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count)
        }

        func sendKey(_ keyCode: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: keyCode) else {
                throw MeetingError.message("Could not construct a key event for the fixture window.")
            }
            window.sendEvent(event)
        }

        func tab(to field: NSTextField, backward: Bool = false, selectAll: Bool = false,
                 _ message: String) async throws {
            try sendKey(48, backward ? "\u{19}" : "\t", modifiers: backward ? .shift : [])
            try await waitForTimeFixture(message) { focused(field) && (!selectAll || fullySelected(field)) }
        }

        window.selectKeyView(preceding: start)
        try await waitForTimeFixture("A field before the flag needs focus.") {
            focused(preceding) && !focused(start) && !focused(end) && !focused(duration)
        }
        try await tab(to: start, selectAll: true, "Tab should enter the flag at start and select its entire value.")
        guard let editor = start.currentEditor() as? NSTextView else {
            throw MeetingError.message("Start needs an active field editor.")
        }
        editor.string = "1030"
        try await tab(to: end, selectAll: true, "Tab should move to end and select its entire value.")
        try await waitForTimeFixture("Tab should commit start and preserve the duration.") {
            start.stringValue == "10:30" && end.stringValue == "12:00"
        }
        try await tab(to: duration, selectAll: true, "Tab should move to duration and select its entire value.")
        try await tab(to: end, backward: true, "Shift-Tab should move from duration to end.")
        try await tab(to: start, backward: true, "Shift-Tab should move from end to start.")
        try await tab(to: end, "Tab should move from start to end.")
        try await tab(to: duration, "Tab should move from end to duration.")
        try await tab(to: token, "Tab from duration should reach the attendee token field.")
        try await tab(to: duration, backward: true, "Shift-Tab from the next control should return to duration.")

        guard window.makeFirstResponder(token) else {
            throw MeetingError.message("The attendee token field needs focus.")
        }
        try await waitForTimeFixture("The attendee token field editor did not become ready.") {
            focused(token) && token.currentEditor() != nil
        }
        var query = ""
        for (code, letter): (UInt16, String) in [(8, "C"), (0, "a"), (15, "r"), (37, "l"), (0, "a")] {
            query += letter
            try sendKey(code, letter, modifiers: letter == "C" ? .shift : [])
            try await waitForTimeFixture("The token field should accept the directory query \(query).") {
                focused(token) && token.currentEditor()?.string == query
            }
        }
        try await waitForTimeFixture("Both directory suggestions should be ready before navigating them. " +
                                     "Received: \(fixture.directoryResultIDs.sorted().joined(separator: ", ")).") {
            fixture.directoryResultIDs.isSuperset(of: ["carla.adler@example.invalid", "carla@example.invalid"])
        }
        try sendKey(125, "\u{F701}")
        try sendKey(36, "\r")
        try await waitForTimeFixture("Return should accept the highlighted directory result and clear the query.") {
            token.currentEditor()?.string.isEmpty == true && sentence.string.contains("carla@example.invalid")
        }
        try sendKey(51, "\u{7F}")
        try await waitForTimeFixture("Backspace should remove the last person.") {
            !sentence.string.contains("carla@example.invalid")
        }
        print("Token navigation selected the second suggestion and removed it with Backspace.")
        try await verifyTimeBandGestures(in: window, view: view, start: start, end: end)
        guard window.makeFirstResponder(end) else {
            throw MeetingError.message("The screenshot should show focus on end.")
        }
        try await waitForTimeFixture("End should remain focused for the screenshot.") {
            focused(end) && fullySelected(end)
        }
        print("Time flag Tab order, whole-value selection, and commit passed.")
    }

    @MainActor
    static func verifyEditShortcuts(in window: NSWindow, view: NSView, presets: Bool, model: MenuModel) async throws {
        func send(_ key: UInt16, _ characters: String, shift: Bool = false) async throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                               modifierFlags: shift ? [.command, .shift] : .command,
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: key) else {
                throw MeetingError.message("Could not construct an edit-menu key event.")
            }
            if characters == "\r" {
                NSApp.sendEvent(event)
            } else if NSApp.mainMenu?.performKeyEquivalent(with: event) != true {
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        view.layoutSubtreeIfNeeded()
        if !presets {
            guard let sentence = sentenceField(in: view), window.firstResponder === sentence.editor else {
                throw MeetingError.message("The sentence should have focus when the composer opens.")
            }
            try await verifySentenceField(sentence, in: window, view: view)
            window.selectKeyView(following: sentence.editor)
            model.openCount += 1
            let deadline = ContinuousClock.now + .seconds(1)
            while window.firstResponder !== sentence.editor, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard window.firstResponder === sentence.editor else {
                throw MeetingError.message("The sentence should regain focus when the composer reopens.")
            }
        }
        func fieldList(in view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { fieldList(in: $0) }
        }
        func field(_ id: String) -> NSTextField? {
            if let native = view.inputField(identifiedBy: id) { return native }
            guard id == "presets.name" else { return nil }
            return fieldList(in: view).first { $0.placeholderString?.hasPrefix("z. B. Kernteam") == true }
        }
        let fields = presets ? ["presets.name", "presets.people.search"]
            : ["time.input.start", "time.input.end", "time.input.duration", "attendees.search", "meeting.sentence"]
        for identifier in fields {
            let editor: NSTextView
            if identifier == "meeting.sentence", let sentence = sentenceField(in: view)?.editor,
               window.makeFirstResponder(sentence) {
                editor = sentence
            } else if let field = field(identifier), window.makeFirstResponder(field),
                      let fieldEditor = field.currentEditor() as? NSTextView {
                editor = fieldEditor
            } else {
                throw MeetingError.message("Cannot focus \(identifier).")
            }
            try await Task.sleep(for: .milliseconds(50))
            editor.insertText("Test", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await Task.sleep(for: .milliseconds(50))
            editor.breakUndoCoalescing()
            editor.undoManager?.removeAllActions()
            editor.setSelectedRange(NSRange(location: 4, length: 0))
            try await send(0, "a")
            guard editor.selectedRange() == NSRange(location: 0, length: 4) else {
                throw MeetingError.message("Command-A did not select the value of \(identifier).")
            }
            guard let items = NSApp.mainMenu?.items.last?.submenu?.items else {
                throw MeetingError.message("The Edit menu is missing.")
            }
            for (key, selector) in [("x", #selector(NSText.cut(_:))), ("c", #selector(NSText.copy(_:))),
                                    ("v", #selector(NSText.paste(_:)))] {
                guard let item = items.first(where: { $0.keyEquivalent == key }),
                      item.action == selector, item.keyEquivalentModifierMask == .command,
                      NSApp.target(forAction: selector, to: nil, from: item) as? NSTextView === editor else {
                    throw MeetingError.message("Command-\(key) did not route to \(identifier).")
                }
            }
            // Exercise the real key equivalents without touching the user's general pasteboard.
            guard let undo = editor.undoManager else {
                throw MeetingError.message("The field editor has no undo manager for \(identifier).")
            }
            // Programmatic typing has no AppKit event group of its own.
            undo.beginUndoGrouping()
            editor.insertText("X", replacementRange: editor.selectedRange())
            editor.breakUndoCoalescing()
            undo.endUndoGrouping()
            try await Task.sleep(for: .milliseconds(50))
            guard undo.canUndo, editor.string == "X" else {
                throw MeetingError.message("The fixture edit was not registered for \(identifier).")
            }
            try await send(6, "z")
            guard editor.string == "Test" else {
                throw MeetingError.message("Command-Z did not restore the value of \(identifier) (got \(editor.string)).")
            }
            try await send(6, "Z", shift: true)
            guard editor.string == "X" else {
                throw MeetingError.message("Shift-Command-Z did not redo the edit in \(identifier).")
            }
            print("Edit menu shortcuts passed in \(identifier).")
        }

        if !presets {
            guard let editor = sentenceField(in: view)?.editor,
                  window.makeFirstResponder(editor) else {
                throw MeetingError.message("The sentence field is missing for the send test.")
            }
            editor.insertText("UI fixture morgen 13:30", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await Task.sleep(for: .milliseconds(800))
            try await send(36, "\r")
            try await Task.sleep(for: .milliseconds(500))
            guard model.created != nil else {
                throw MeetingError.message("Command-Return did not send the fixture meeting.")
            }
            print("Command-Return sent a fixture meeting from the sentence field.")
        }
    }

    @MainActor
    private static func sentenceField(in view: NSView) -> SentenceScrollView? {
        (view as? SentenceScrollView) ?? view.subviews.lazy.compactMap { sentenceField(in: $0) }.first
    }

    @MainActor
    private static func verifySentenceField(_ field: SentenceScrollView, in window: NSWindow, view: NSView) async throws {
        let editor = field.editor
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw MeetingError.message(message) }
        }
        func send(_ key: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) async throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: key) else {
                throw MeetingError.message("Cannot construct a sentence-field key event.")
            }
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(50))
        }
        let line = SentenceScrollView.lineHeight
        let width = field.bounds.width
        for (text, visible, full) in [("", 1, 1)] + SentenceFixture.allCases.map({ fixture in
            let lines = Int(fixture.rawValue)!
            return (fixture.text, min(4, lines), lines)
        }) {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await Task.sleep(for: .milliseconds(70))
            view.layoutSubtreeIfNeeded()
            let measured = field.metrics(at: width)
            try require(measured.visible == CGFloat(visible) * line && measured.full == CGFloat(full) * line,
                        "Expected \(visible)/\(full) sentence lines, got \(measured.visible / line)/\(measured.full / line).")
            try require(field.bounds.height == measured.visible, "The field should be laid out at its capped height.")
            let scroller = field.verticalScroller
            let hasThumb = scroller?.isEnabled == true && (scroller?.knobProportion ?? 1) < 1
            try require(hasThumb == (full > visible),
                        "Scrollbar visibility should match overflow at \(visible)/\(full) lines.")
            try require((field.contentView.layer?.mask != nil) == (full > visible),
                        "Fade edges should appear only when text is clipped.")
        }
        func checkFade(at offset: CGFloat, top: Bool, bottom: Bool) throws {
            field.contentView.scroll(to: CGPoint(x: 0, y: offset))
            field.reflectScrolledClipView(field.contentView)
            let colors = (field.contentView.layer?.mask as? CAGradientLayer)?.colors as? [CGColor]
            try require(colors?.first?.alpha == (top ? 0 : 1) && colors?.last?.alpha == (bottom ? 0 : 1),
                        "The fade should indicate the text beyond the visible edges at offset \(offset).")
        }
        try checkFade(at: 0, top: false, bottom: true)
        try checkFade(at: line, top: true, bottom: true)
        try checkFade(at: line * 2, top: true, bottom: false)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Demo\r\n morgen\r10\nUhr\u{2028}mit Team Alle", forType: .string)
        editor.selectAll(nil)
        try require(editor.readSelection(from: pasteboard), "The editor did not accept plain text from the pasteboard.")
        try require(editor.string == "Demo  morgen 10 Uhr mit Team Alle", "Pasted newlines did not become spaces.")
        editor.insertText("UI fixture morgen 13:30", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await send(36, "\r")
        try require(editor.string == "UI fixture morgen 13:30" && window.firstResponder === editor,
                    "Return should keep the sentence and focus, without inserting a newline.")
        try await send(48, "\t")
        try require(window.firstResponder !== editor, "Tab should move out of the sentence field.")
        try await send(48, "\u{19}", modifiers: .shift)
        try require(window.firstResponder === editor, "Shift-Tab should move back into the sentence field.")
        print("Sentence focus, Tab, Return, paste normalization, four-line cap, and overflow cues passed.")
    }

    @MainActor
    static func verifyBackNavigation(in window: NSWindow, model: MenuModel) async throws {
        func send(_ key: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) async throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: key) else {
                throw MeetingError.message("Could not construct a navigation key event.")
            }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(100))
        }

        model.page = .settings
        try await send(53, "\u{1B}")
        guard model.page == .meeting else { throw MeetingError.message("Escape did not leave Settings.") }

        model.page = .presets
        try await send(33, "[", modifiers: .command)
        guard model.page == .meeting else { throw MeetingError.message("Command-[ did not leave Invite Presets.") }

        model.page = .settings
        model.confirmingSignOut = true
        try await send(53, "\u{1B}")
        guard model.page == .settings, !model.confirmingSignOut, model.username != nil else {
            throw MeetingError.message("Escape should cancel the confirmation and leave the account signed in.")
        }
        try await send(53, "\u{1B}")
        guard model.page == .meeting else { throw MeetingError.message("A second Escape did not return to New Meeting.") }
        print("Escape and Command-[ returned to New Meeting. Escape cancelled sign-out confirmation first.")
    }

    @MainActor
    private static func verifyTimeBandGestures(in window: NSWindow, view: NSView,
                                               start: NSTextField, end: NSTextField) async throws {
        func track(in view: NSView) -> NSView? {
            if view.identifier?.rawValue == "time.band.track" { return view }
            return view.subviews.lazy.compactMap { track(in: $0) }.first
        }
        try await waitForTimeFixture("The fixture could not locate the time band for mouse events.") {
            view.layoutSubtreeIfNeeded()
            guard let band = track(in: view) else { return false }
            return band.window === window && band.bounds.width > 0
        }
        guard let band = track(in: view) else {
            throw MeetingError.message("The fixture could not locate the time band for mouse events.")
        }

        func bandBounds() -> CGRect {
            view.layoutSubtreeIfNeeded()
            return band.convert(band.bounds, to: nil)
        }
        func x(_ minute: Int) -> CGFloat {
            let bounds = bandBounds()
            return bounds.minX + CGFloat(minute - 480) / 720 * bounds.width
        }

        var eventNumber = 0
        func gesture(from: CGFloat, to: CGFloat, holdingUntil: (() -> Bool)? = nil) async throws {
            // A click in a non-key AppKit window can be consumed by activation.
            window.makeKey()
            try await waitForTimeFixture("The fixture must be key before sending a time-band gesture.") {
                window.isKeyWindow
            }

            eventNumber += 1
            func send(_ type: NSEvent.EventType, at x: CGFloat, pressure: Float) async throws {
                let location = CGPoint(x: x, y: bandBounds().midY)
                guard let event = NSEvent.mouseEvent(with: type, location: location,
                                                     modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber,
                                                     clickCount: 1, pressure: pressure) else {
                    throw MeetingError.message("The fixture could not construct a mouse event.")
                }
                NSApp.postEvent(event, atStart: false)
                // Pace pointer samples. The assertions below wait for the observed interval.
                try await Task.sleep(for: .milliseconds(20))
            }

            try await send(.leftMouseDown, at: from, pressure: 1)
            if from != to {
                for step in 1...4 {
                    try await send(.leftMouseDragged, at: from + (to - from) * CGFloat(step) / 4, pressure: 1)
                }
            }
            if let holdingUntil {
                try await waitForTimeFixture("Holding the drag near the edge did not scroll the band and extend the interval.",
                                             until: holdingUntil)
            }
            try await send(.leftMouseUp, at: to, pressure: 0)
        }

        func check(_ expectedStart: String, _ expectedEnd: String, _ action: String) async throws {
            try await waitForTimeFixture("\(action): expected \(expectedStart)–\(expectedEnd), saw \(start.stringValue)–\(end.stringValue).") {
                start.stringValue == expectedStart && end.stringValue == expectedEnd
            }
        }

        try await gesture(from: x(795), to: x(795))
        try await check("13:15", "14:45", "Clicking the empty track keeps the duration")
        try await gesture(from: x(900), to: x(960))
        try await check("15:00", "16:00", "Dragging the empty track draws an interval")
        try await gesture(from: x(930), to: x(960))
        try await check("15:30", "16:30", "Dragging the selection moves an interval")
        try await gesture(from: x(930) + 2, to: x(900) + 2)
        try await check("15:00", "16:30", "Dragging the leading handle resizes an interval")
        try await gesture(from: x(990) - 2, to: x(1005) - 2)
        try await check("15:00", "16:45", "Dragging the trailing handle resizes an interval")
        let extendsPastEdge = { start.stringValue == "19:00" && ((try? InvitationTime.parseClock(end.stringValue)) ?? 0) >= 1215 }
        try await gesture(from: x(1140), to: x(1200) - 1, holdingUntil: extendsPastEdge)
        try await waitForTimeFixture("The interval should remain extended after releasing the drag.", until: extendsPastEdge)
        print("The time band passed click, draw, move, both resize gestures, and edge scrolling in its fixture window.")
    }

    @MainActor
    static func capture(_ view: NSView, to file: URL) throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw MeetingError.message("Could not allocate the popover screenshot.")
        }
        view.cacheDisplay(in: view.bounds, to: image)
        // The native popover material lives outside the hosted view capture.
        guard let rendered = image.cgImage,
              let composite = CGContext(data: nil, width: rendered.width, height: rendered.height,
                                        bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MeetingError.message("Could not composite the popover screenshot.")
        }
        let bounds = CGRect(x: 0, y: 0, width: rendered.width, height: rendered.height)
        composite.setFillColor(NSColor.windowBackgroundColor.cgColor)
        composite.fill(bounds)
        composite.draw(rendered, in: bounds)
        guard let opaque = composite.makeImage(),
              let png = NSBitmapImageRep(cgImage: opaque).representation(using: .png, properties: [:]) else {
            throw MeetingError.message("Could not encode the popover screenshot.")
        }
        try png.write(to: file, options: .atomic)
    }
}

struct UITestFixture {
    let directory: URL
    let session: Session
    let filled: Bool
    let presetFixture: PresetFixture?
    let timeFixture: TimeFixture?

    static func busyTimes(in week: DateInterval) -> [CalendarBusyTime] {
        let calendar = MeetingSentence().calendar
        return (0..<7).flatMap { day -> [CalendarBusyTime] in
            guard let date = calendar.date(byAdding: .day, value: day, to: week.start) else { return [] }
            let blocks = [(9 * 60, 30, "Daily"), (12 * 60, 30, "Standortplanung"), (14 * 60, 90, "Kunde Weekly")]
            return blocks.compactMap { minutes, duration, title in
                guard let start = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: date)
                else { return nil }
                return CalendarBusyTime(interval: DateInterval(start: start, duration: Double(duration * 60)), title: title)
            }
        }
    }

    init(filled: Bool, presetFixture: PresetFixture?, timeFixture: TimeFixture?) throws {
        self.filled = filled
        self.presetFixture = presetFixture
        self.timeFixture = timeFixture
        directory = FileManager.default.temporaryDirectory.appending(path: "meeting-creator-ui-\(UUID())")
        let store = LocalStore(account: "ui-fixture", base: directory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            if presetFixture != .empty {
                try store.savePreset(Preset(name: "Team Alle", people: FixtureGraph.group))
                try store.savePreset(Preset(name: "Studio team", people: Array(FixtureGraph.people.prefix(2))))
                try store.savePreset(Preset(name: "Project leads", people: Array(FixtureGraph.people.suffix(2))))
            }
            if presetFixture == .many {
                let more = [
                    Person(name: "Lea Wagner", email: "lea.wagner@example.invalid"),
                    Person(name: "Mehmet Yilmaz", email: "mehmet@example.invalid"),
                    Person(name: "Sofia Rossi", email: "sofia@example.invalid"),
                    Person(name: "Paul Neumann", email: "paul@example.invalid"),
                ]
                try store.savePreset(Preset(name: "Alle Standorte", people: FixtureGraph.group + FixtureGraph.people + more))
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        let graph = FixtureGraph()
        let service = MeetingService(send: { try await graph.send($0) }, pause: { _ in })
        session = Session(service: service, store: store, username: "fixture@example.invalid", account: nil, directory: nil)
    }
}

private actor FixtureGraph {
    static let people = [
        Person(name: "Anna Montgomery-Wellington", email: "anna@example.invalid"),
        Person(name: "Ben Christopher van der Meer", email: "ben@example.invalid"),
        Person(name: "Carla Fernández del Castillo", email: "carla@example.invalid"),
    ]

    static let group = [
        Person(name: "Anna Bauer", email: "anna.bauer@example.invalid"),
        Person(name: "Ben Weber", email: "ben.weber@example.invalid"),
        Person(name: "Carla Lang", email: "carla.lang@example.invalid"),
        Person(name: "Jonas Keller", email: "jonas@example.invalid"),
        Person(name: "Lea Weiss", email: "lea@example.invalid"),
        Person(name: "Nora Schmid", email: "nora@example.invalid"),
    ]

    private var settings: [String: Any] = [
        "recordAutomatically": false,
        "allowRecording": true,
        "allowTranscription": true,
    ]

    func send(_ request: GraphRequest) throws -> Data {
        switch (request.method, request.path) {
        case ("GET", ["users"]):
            let filter = request.query.first { $0.name == "$filter" }?.value ?? ""
            let quoted = filter.matches(of: /\beq '((?:[^']|'')+)'/).map {
                String($0.1).replacingOccurrences(of: "''", with: "'").lowercased()
            }
            let term = filter.components(separatedBy: ",'").dropFirst().first?
                .components(separatedBy: "')").first?.replacingOccurrences(of: "''", with: "'").lowercased() ?? ""
            let directoryOnly = Person(name: "Carla Adler", email: "carla.adler@example.invalid")
            let matches = (Self.people + Self.group + [directoryOnly]).filter { person in
                let name = person.name.lowercased()
                let parts = name.split(separator: " ").map(String.init)
                if !quoted.isEmpty { return quoted.contains { $0 == name || $0 == person.id || parts.contains($0) } }
                return parts.contains { $0.hasPrefix(term) } || person.id.hasPrefix(term)
            }
            return try JSONSerialization.data(withJSONObject: [
                "value": matches.map { ["displayName": $0.name, "mail": $0.email] }
            ])
        case ("GET", ["me", "calendarView"]):
            let format = ISO8601DateFormatter()
            guard let start = request.query.first?.value.flatMap({ format.date(from: $0) }),
                  let end = request.query.dropFirst().first?.value.flatMap({ format.date(from: $0) }) else {
                throw MeetingError.message("Missing fixture calendar range.")
            }
            let events = UITestFixture.busyTimes(in: DateInterval(start: start, end: end)).map { event -> [String: Any] in
                ["start": ["dateTime": format.string(from: event.interval.start), "timeZone": "UTC"],
                 "end": ["dateTime": format.string(from: event.interval.end), "timeZone": "UTC"],
                 "subject": event.title]
            }
            return try JSONSerialization.data(withJSONObject: ["value": events])
        case ("POST", ["me", "events"]):
            settings = ["recordAutomatically": false, "allowRecording": true, "allowTranscription": true]
            return Data(#"{"id":"fixture-event","onlineMeeting":{"joinUrl":"https://example.invalid/fixture-meeting"}}"#.utf8)
        case ("PATCH", ["me", "onlineMeetings", "fixture-meeting"]):
            guard let body = request.body else { throw MeetingError.message("Missing fixture settings.") }
            guard let update = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                throw MeetingError.message("Invalid fixture settings.")
            }
            settings.merge(update) { _, value in value }
            return Data()
        case ("GET", ["me", "onlineMeetings"]), ("GET", ["me", "onlineMeetings", "fixture-meeting"]):
            var meeting: [String: Any] = settings
            meeting["id"] = "fixture-meeting"
            let output: [String: Any] = request.path.count == 2 ? ["value": [meeting]] : meeting
            return try JSONSerialization.data(withJSONObject: output)
        default:
            throw MeetingError.message("Unsupported fixture request \(request.method) /\(request.path.joined(separator: "/")).")
        }
    }
}
