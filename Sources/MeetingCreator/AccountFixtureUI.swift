#if DEBUG
import AppKit
import MeetingCore

extension UITestOptions {
    @MainActor
    static func verifyAccountSettings(in view: NSView, model: MenuModel, screenshot: URL?,
                                      sizeToFit: () -> Void) async throws {
        func wait(_ message: String, until check: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !check(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(40))
                sizeToFit()
            }
            guard check() else { throw MeetingError.message(message) }
        }

        func clickLastAvatar(count: Int) throws {
            guard let window = view.window else { throw MeetingError.message("The settings fixture has no window.") }
            // The account strip starts under the settings header. Each avatar occupies 32 points plus an 8-point gap.
            let y = view.isFlipped ? view.bounds.minY + 84 : view.bounds.maxY - 84
            let point = view.convert(NSPoint(x: CGFloat(41 + 40 * (count - 1)), y: y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                    throw MeetingError.message("Could not build an in-app avatar click.")
                }
                window.sendEvent(event)
            }
        }

        try await wait("Cached fixture accounts did not restore.") { !model.restoring && !model.accounts.isEmpty }
        let count = model.accounts.count
        let first = model.accounts[0]
        let expired = model.accounts[count - 1]
        if count > 1 {
            guard await model.selectAccount(first) else { throw MeetingError.message("Could not set the fixture default.") }
        }
        try await wait("The expired fixture account should be flagged.") {
            model.accountsNeedingSignIn == [expired.selection]
        }
        sizeToFit()
        if let screenshot { try capture(view, to: screenshot) }

        let overviewHeight = view.bounds.height
        try clickLastAvatar(count: count)
        try await wait("The avatar did not navigate to the account settings.") { view.bounds.height != overviewHeight }
        if let screenshot {
            try capture(view, to: screenshot.deletingLastPathComponent().appending(path: "accounts-\(count)-detail.png"))
        }

        await model.reauthenticate(expired)
        guard !model.accountsNeedingSignIn.contains(expired.selection), model.defaultAccount == first else {
            throw MeetingError.message("Reauthentication did not clear the warning or changed the default sender.")
        }
        if count > 1 {
            guard await model.selectAccount(expired), model.defaultAccount == expired else {
                throw MeetingError.message("The default sender did not change.")
            }
        }
        await model.signOut(expired)
        guard !model.accounts.contains(expired) else { throw MeetingError.message("The account was not removed.") }
        print("Settings: \(count) accounts, expired-avatar navigation, reauthentication, default sender and sign-out passed.")
    }

    @MainActor
    static func verifyAccountFlow(in window: NSWindow, view: NSView, model: MenuModel, screenshot: URL?,
                                  sizeToFit: () -> Void) async throws {
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw MeetingError.message(message + (model.notice.map { " " + $0 } ?? "")) }
        }

        func wait(_ message: String, until check: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(7)
            while !check(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(40))
                view.layoutSubtreeIfNeeded()
            }
            try require(check(), message)
        }

        func field(_ id: String) throws -> NSTextField {
            view.layoutSubtreeIfNeeded()
            if let field = view.inputField(identifiedBy: id) { return field }
            throw MeetingError.message("Could not find fixture field \(id).")
        }

        func sentenceEditor(in root: NSView) -> SentenceTextView? {
            (root as? SentenceTextView) ?? root.subviews.lazy.compactMap { sentenceEditor(in: $0) }.first
        }

        func sentenceText() -> String? {
            view.layoutSubtreeIfNeeded()
            return sentenceEditor(in: view)?.string
        }

        func write(_ text: String, into id: String) throws {
            let editor: NSTextView
            if id == "meeting.sentence" {
                view.layoutSubtreeIfNeeded()
                guard let sentence = sentenceEditor(in: view), window.makeFirstResponder(sentence) else {
                    throw MeetingError.message("Could not focus fixture sentence.")
                }
                editor = sentence
            } else {
                let input = try field(id)
                input.selectText(nil)
                guard let fieldEditor = input.currentEditor() as? NSTextView else {
                    throw MeetingError.message("Could not focus fixture field \(id) (enabled: \(input.isEnabled)).")
                }
                editor = fieldEditor
            }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }

        func submit() throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                               isARepeat: false, keyCode: 36) else {
                throw MeetingError.message("Could not build an in-app Return event.")
            }
            window.sendEvent(event)
        }

        func clickSend() throws {
            sizeToFit()
            view.layoutSubtreeIfNeeded()
            let y = view.isFlipped ? view.bounds.maxY - 33 : view.bounds.minY + 33
            let point = view.convert(NSPoint(x: view.bounds.midX, y: y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                    throw MeetingError.message("Could not build an in-app Send click.")
                }
                window.sendEvent(event)
            }
        }

        let a = AccountFixture.first
        let b = AccountFixture.second
        try await wait("Fixture account A did not restore.") { model.activeAccount == a && !model.restoring }
        let preset = try Preset(name: "Team Alle", people: [Person(name: "Team Alle", email: "team@example.invalid")])
        await model.savePreset(preset, replacing: nil)
        try require(model.presets.map(\.name) == ["Team Alle"], "The shared preset did not save.")

        try write("UI B morgen 13:30 mit Team Alle", into: "meeting.sentence")
        try submit()
        try await wait("The initial sentence did not resolve.") {
            (try? field("attendees.search").isEnabled) == true
        }
        try write("Suchperson", into: "attendees.search")
        try await Task.sleep(for: .milliseconds(650))
        try submit()
        try await wait("Person selected in A should be in the draft.") {
            (sentenceText()?.contains("anna@firma-a.example.invalid")) == true
        }

        await model.signIn(prompt: .selectAccount)
        try require(model.accounts == [a, b], "Adding B should retain A.")
        try require(await model.selectAccount(a), "Could not return to A after adding B.")
        try write("UI B morgen 13:30 mit Team Alle und Anna als Firma B", into: "meeting.sentence")
        try submit()
        try await wait("Return in the sentence did not switch to B.") { model.activeAccount == b }
        try await wait("The sender command did not finish.") {
            (sentenceText()?.contains("als Firma B")) == true
        }
        try require(model.presets.map(\.name) == ["Team Alle"], "The shared preset should remain visible in B.")
        if let screenshot {
            sizeToFit()
            try capture(view, to: screenshot)
        }
        try clickSend()
        try await wait("Sending from B did not complete.") { model.created?.eventID == "ui-b" }

        let recent = try await model.sentenceSession().store.recentInvitees()
        try require(recent.contains { $0.email == "anna@firma-a.example.invalid" }, "The sent recipient should be recent.")
        try write("UI A morgen 14:30 als Firma A", into: "meeting.sentence")
        try submit()
        try await wait("Return in the sentence did not switch to A.") { model.activeAccount == a }
        try await wait("The second sender command did not finish.") {
            (sentenceText()?.contains("als Firma A")) == true
        }
        try await Task.sleep(for: .milliseconds(350))
        try clickSend()
        try await wait("Sending from A did not complete.") { model.created?.eventID == "ui-a" }
        let sharedRecent = try await model.sentenceSession().store.recentInvitees()
        try require(sharedRecent.map(\.id) == recent.map(\.id), "Recent recipients should be shared.")

        try write("Duo", into: "attendees.search")
        try await Task.sleep(for: .milliseconds(700))
        let deduplicated = try await model.search("Duo")
        try require(deduplicated.matches.count == 1, "The same guest must appear once across tenants.")
        try require(deduplicated.matches.first?.sources == ["Firma A", "Firma B"], "The guest should show both origins.")
        if let screenshot {
            sizeToFit()
            try capture(view, to: screenshot.deletingLastPathComponent().appending(path: "search.png"))
        }

        try write("Ausfall", into: "attendees.search")
        let degraded = try await model.search("Ausfall")
        try require(degraded.people.map(\.email) == ["anna@firma-a.example.invalid"], "A should return results while B is down.")
        try require(degraded.unavailable == ["Firma B"], "Only B should show a search warning.")
        if let screenshot {
            try await Task.sleep(for: .milliseconds(500))
            sizeToFit()
            try capture(view, to: screenshot.deletingLastPathComponent().appending(path: "search-unavailable.png"))
        }
        let started = ContinuousClock.now
        let slow = try await model.search("Langsam")
        try require(started.duration(to: .now) < .seconds(5), "The slow tenant exceeded its search deadline.")
        try require(slow.people.count == 1 && slow.unavailable == ["Firma B"], "A should return results while B times out.")

        model.directoryScope = .sender
        let senderOnly = try await model.search("Duo")
        try require(senderOnly.matches.first?.sources == ["Firma A"], "Sender-only search should use A.")
        model.directoryScope = .all

        model.page = .settings
        try await Task.sleep(for: .milliseconds(150))
        if let screenshot {
            sizeToFit()
            try capture(view, to: screenshot.deletingLastPathComponent().appending(path: "settings.png"))
        }

        await model.signOut(b)
        try require(model.accounts == [a] && model.activeAccount == a, "Removing B must leave A selected.")
        await model.signIn(prompt: .login)
        try require(model.accounts == [a, b], "B should be able to sign in again.")
        try require(await model.selectAccount(a), "The restored default should be A.")
        print("App: added and removed B, retained selected recipients, switched B/A via Return, sent to loopback, and checked shared presets/recents.")
        print("Personensuche: deduped guest with Firma A and Firma B origins, retained A on B HTTP failure and timeout, checked sender-only scope.")
    }
}
#endif
