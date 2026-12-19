import AppKit
import MeetingCore
import SwiftUI

struct CreatePanel: View {
    private enum Focus: Hashable { case sentence, title, week }

    private struct ParseRequest: Identifiable {
        let id = UUID()
        let sentence: String
        let immediate: Bool
    }

    let model: MenuModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: Focus?
    @State private var titleRowWidth: CGFloat = 382
    @State private var stampWidth: CGFloat = 90
    @State private var draft: SentenceResolution
    @State private var sentence: String
    @State private var request: ParseRequest?
    @State private var parsing = false
    @State private var suggestedPeople: [Person] = []
    @State private var error: String?
    @State private var showFallbackHint = false
    @State private var calendarError = false
    @State private var timeError: String?
    @State private var busyTimes: [CalendarBusyTime] = []
    @State private var weekDay: Date
    @State private var receipt: String?

    private var context: MeetingSentence { MeetingSentence() }
    private var calendar: Calendar { context.calendar }
    private var week: DateInterval { calendar.dateInterval(of: .weekOfYear, for: weekDay)! }
    private var time: InvitationTime { InvitationTime(start: draft.minutes, duration: draft.duration) }

    init(model: MenuModel) {
        self.model = model
        let context = MeetingSentence()
        let today = context.calendar.startOfDay(for: context.now)
        var draft = SentenceResolution(day: today, recording: model.recordNewMeetings)
        if model.filledFixture {
            draft.title = model.timeFixture == .longTitle
                ? "Startfreigabe der überarbeiteten MeetingCreator-App mit Auswertung des Pilotbetriebs, Zeitplan für die Teams-Einführung und Übergabe an den internen Support"
                : "Sprint Review"
            draft.day = context.calendar.date(byAdding: .day, value: 1, to: today) ?? today
            let morning = model.timeFixture == .normal || model.timeFixture?.axisViewport != nil
            draft.minutes = morning ? 10 * 60 : 13 * 60 + 30
            draft.duration = morning ? 90 : 45
            let time = InvitationTime(start: draft.minutes, duration: draft.duration)
            if model.timeFixture == .edited,
               let moved = try? time.editing(.start, text: "1030"),
               let extended = try? moved.editing(.duration, text: "3 h 45 min") {
                draft.minutes = extended.start
                draft.duration = extended.duration
            }
            if model.timeFixture == .invalid {
                do { _ = try time.editing(.end, text: "11:00") }
                catch { _timeError = State(initialValue: error.localizedDescription) }
            }
            if let preset = model.presets.first(where: { $0.name == "Team Alle" }) {
                draft.selection.add(.preset(preset))
                if let jonas = preset.people.first(where: { $0.name.hasPrefix("Jonas") }) {
                    draft.selection.setExcluded(jonas, true)
                }
            }
        }
        _draft = State(initialValue: draft)
        _weekDay = State(initialValue: draft.day)
        if model.filledFixture, let week = context.calendar.dateInterval(of: .weekOfYear, for: draft.day) {
            _busyTimes = State(initialValue: UITestFixture.busyTimes(in: week))
        }
        _sentence = State(initialValue: model.filledFixture ? draft.sentence(using: context, recordingDefault: model.recordNewMeetings) : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            sentenceField
            card
            sendSummary
            confirmation
            sendButton
        }
        .defaultFocus($focus, .sentence)
        .onChange(of: model.openCount) { focus = .sentence }
        .onChange(of: model.recordNewMeetings) {
            if sentence.isEmpty { draft.recording = model.recordNewMeetings }
        }
        .onChange(of: model.recognitionOptions) {
            if parsing { parse(sentence, immediate: true) }
        }
        .task(id: request?.id) { await interpret(request) }
        .task(id: week.start) { await loadBusyTimes() }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: model.created?.eventID)
    }

    private var sentenceField: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "text.cursor").foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                TextField("Sprint Review morgen 13:30 mit Team Alle …", text: Binding(
                    get: { sentence },
                    set: {
                        guard sentence != $0 else { return }
                        parse($0, immediate: false)
                    }
                ))
                .textFieldStyle(.plain)
                .focused($focus, equals: .sentence)
                .onSubmit { parse(sentence, immediate: true) }
                .accessibilityLabel("Satzzeile")
                .accessibilityIdentifier("meeting.sentence")
                if parsing {
                    Text("versteht …").font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("sentence.parsing")
                }
            }
            .padding(10)
            .modifier(InputSurface(focused: focus == .sentence))

        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 11) {
            titleRow
            WeekStrip(calendar: calendar, today: context.now, week: week, selected: draft.day,
                      busy: busyTimes.map(\.interval), select: chooseDay, navigate: moveWeek)
                .focusable()
                .focused($focus, equals: .week)
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                    switch press.key {
                    case .leftArrow: moveDay(-1)
                    case .rightArrow: moveDay(1)
                    case .upArrow: moveDay(-7)
                    default: moveDay(7)
                    }
                    return .handled
                }
            TimeBand(time: time, initialViewport: model.timeBandViewport, busy: dayBusy.map(\.range), fixtureDragging: model.timeFixture == .dragging,
                     moveDay: moveDay, update: updateTime, edit: editTime)
            Divider()
            PeoplePicker(model: model, selection: Binding(get: { draft.selection }, set: {
                draft.selection = $0
                rewrite()
            }), accessibilityScope: "attendees", includePresets: true,
                          initiallyExpanded: model.filledFixture ? ["team alle"] : [])
            if !suggestedPeople.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Vorgeschlagene Personen").font(.caption).foregroundStyle(.secondary)
                    ChipFlow {
                        ForEach(suggestedPeople) { person in
                            personChoice(person) {
                                draft.selection.add(.person(person))
                                rewrite()
                            }
                            .accessibilityLabel("\(person.name) hinzufügen")
                            .accessibilityIdentifier("attendees.suggestion.\(person.id)")
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("attendees.suggestions")
            }

        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.09))
                .allowsHitTesting(false)
        }
    }

    private var titleRow: some View {
        let inlineWidth = titleRowWidth - stampWidth - 10
        let stacked = !titleFits(at: 12, width: inlineWidth)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 5))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        let width = stacked ? titleRowWidth : inlineWidth
        let fontSize = stride(from: CGFloat(23), through: 8, by: -1).first { titleFits(at: $0, width: width) } ?? 8
        return layout {
            TextField("Titel", text: Binding(get: { draft.title }, set: {
                guard draft.title != $0 else { return }
                draft.title = $0
                rewrite()
            }), axis: .vertical)
            .font(.system(size: fontSize, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)
            .textFieldStyle(.plain)
            .focused($focus, equals: .title)
            .modifier(InputSurface(focused: focus == .title, quiet: true))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("meeting.title")

            Toggle(isOn: Binding(get: { draft.recording != false }, set: {
                draft.recording = $0
                rewrite()
            })) {
                Text(draft.recording != false ? "● WIRD\nAUFGEZEICHNET" : "○ AUTOMATIK\nAUS")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .multilineTextAlignment(.center)
            }
            .fixedSize(horizontal: true, vertical: true)
            .toggleStyle(RecordingStamp())
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { stampWidth = $0 }
            .accessibilityLabel("Automatisch aufzeichnen und transkribieren")
            .accessibilityIdentifier("meeting.record-automatically")
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { titleRowWidth = $0 }
    }

    private func titleFits(at size: CGFloat, width: CGFloat) -> Bool {
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let bounds = CGSize(width: max(1, width - 8), height: CGFloat.greatestFiniteMagnitude)
        let height = (draft.title as NSString).boundingRect(
            with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]
        ).height
        return height <= 3 * ceil(font.ascender - font.descender + font.leading)
    }

    private var sendSummary: some View {
        let people = draft.selection.people
        return VStack(alignment: .leading, spacing: 5) {
            if let account = model.activeAccount {
                Label(model.accountLabel(account), systemImage: "person.crop.circle")
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("meeting.summary.sender")
            }
            if let missing = missingRequirement {
                Label(missing, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("meeting.summary.hint")
            } else {
                Label(scheduleSummary, systemImage: "calendar")
                    .fontWeight(.medium)
                    .accessibilityIdentifier("meeting.summary.time")
            }
            if !people.isEmpty {
                HStack(spacing: 7) {
                    InviteAvatars(people: people)
                    Text(attendeeSummary(people)).lineLimit(1)
                        .accessibilityIdentifier("meeting.summary.people")
                }
                .foregroundStyle(.secondary)
            } else if missingRequirement == nil {
                Label(suggestedPeople.isEmpty ? "Nur für dich" : "Übernimm eine vorgeschlagene Person, um sie einzuladen.",
                      systemImage: "person")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("meeting.summary.people")
            }
            summaryNotices
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting.summary")
    }

    @ViewBuilder private var summaryNotices: some View {
        if model.showClaudeOffer {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Claude Code gefunden – für die Satzerkennung verwenden?")
                    Button("Claude Code aktivieren") { model.recognitionOptions.claudeEnabled = true }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("recognition.claude.opt-in")
                }
                Spacer(minLength: 0)
                Button { model.showClaudeOffer = false } label: { Image(systemName: "xmark").padding(4) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hinweis schließen")
                    .accessibilityIdentifier("recognition.claude.dismiss-offer")
            }
            .onAppear { model.markClaudeOfferSeen() }
        }
        if let message = error ?? model.notice {
            Label(message, systemImage: "exclamationmark.circle")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(error == nil ? "app.notice" : "sentence.error")
        }
        if showFallbackHint {
            Text("Die Ersatz-Erkennung versteht einfache Sätze. Weitere Anbieter findest du unter Satzerkennung.")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("sentence.fallback")
        }
        if !draft.issues.isEmpty {
            ForEach(draft.issues) { issue in
                VStack(alignment: .leading, spacing: 5) {
                    Text(issue.candidates.isEmpty ? issue.message : "Wen meinst du mit „\(issue.term)“?")
                        .accessibilityIdentifier("sentence.issue.\(issue.id)")
                    ChipFlow() {
                        ForEach(issue.candidates) { person in
                            personChoice(person) {
                                if issue.exclusion { draft.selection.setExcluded(person, true) }
                                else { draft.selection.add(.person(person)) }
                                draft.issues.removeAll { $0.id == issue.id }
                                rewrite()
                            }
                            .accessibilityIdentifier("sentence.choose.\(issue.id).\(person.id)")
                        }
                    }
                }
            }
            Button("Offene Namen verwerfen") {
                draft.issues = []
                rewrite()
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("sentence.discard-issues")
        }
        if calendarError {
            Label("Kalenderbelegung nicht verfügbar", systemImage: "exclamationmark.calendar")
                .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(Array(conflicts.enumerated()), id: \.offset) { _, event in
            Label {
                let end = event.range.upperBound == 1440 ? "24:00" : MeetingSentence.clock(event.range.upperBound)
                Text("Überschneidung mit \(event.title), \(MeetingSentence.clock(event.range.lowerBound))–\(end)")
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            .font(.caption).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("meeting.overlap")
        }
        if let timeError {
            Label(timeError, systemImage: "exclamationmark.circle")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("time.error")
        }
        pendingNotice
    }

    private func personChoice(_ person: Person, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                InviteAvatars(people: [person])
                VStack(alignment: .leading, spacing: 0) {
                    Text(person.name).fontWeight(.medium)
                    Text(person.email).font(.caption2).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .background(Color.accentColor.opacity(0.10), in: Capsule())
        .overlay { Capsule().strokeBorder(Color.accentColor.opacity(0.3)).allowsHitTesting(false) }
    }

    private func attendeeSummary(_ people: [Person]) -> String {
        let selection = draft.selection
        for chip in selection.chips {
            guard case .preset(let preset) = chip else { continue }
            let included = Set(preset.people.filter { !selection.isExcluded($0) }.map(\.id))
            guard !included.isEmpty else { continue }
            let rest = people.filter { !included.contains($0.id) }.count
            return "mit \(preset.name) (\(included.count))" + others(rest)
        }
        guard let first = people.first else { return "Nur für dich" }
        return "mit \(first.name)" + others(people.count - 1)
    }

    private func others(_ count: Int) -> String {
        switch count {
        case 0: ""
        case 1: " und einer weiteren Person"
        default: " und \(count) weiteren"
        }
    }

    private var sendButton: some View {
        InvitationActionButton(label: model.busy ? "Wird gesendet …" : sendLabel, shortcut: .return, hint: "⌘↩",
                               unavailable: missingRequirement != nil || model.busy, action: send)
            .accessibilityIdentifier("meeting.create")
    }

    private var sendLabel: String {
        switch draft.selection.people.count {
        case 0: "Meeting für mich erstellen"
        case 1: "An 1 Person senden"
        case let count: "An \(count) Personen senden"
        }
    }

    private var missingRequirement: String? {
        if parsing { return "Satz wird verstanden …" }
        if model.pending != nil { return "Bestätige die Aufzeichnung des letzten Meetings." }
        if error != nil { return "Prüfe die Satzzeile." }
        if !draft.issues.isEmpty { return "Prüfe die offenen Personen oder Gruppen." }
        if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return draft.minutes == nil ? "Gib dem Meeting einen Titel und wähle eine Uhrzeit." : "Gib dem Meeting einen Titel."
        }
        guard let minutes = draft.minutes else { return "Wähle die Uhrzeit für dein Meeting." }
        do {
            try time.checkCalendarDay(draft.day, using: context)
            _ = try context.start(day: draft.day, minutes: minutes)
        }
        catch { return error.localizedDescription }
        return nil
    }

    @ViewBuilder private var pendingNotice: some View {
        if let pending = model.pending {
            Label("Meeting erstellt · Aufzeichnung unbestätigt", systemImage: "exclamationmark.circle")
                .foregroundStyle(.orange)
            HStack(spacing: 12) {
                Button("Erneut bestätigen") {
                    let opening = model.openCount
                    Task {
                        await model.retryRecording()
                        if !model.popoverIsOpen || model.openCount != opening { model.created = nil }
                    }
                }
                .accessibilityIdentifier("meeting.retry-recording")
                .disabled(model.busy)
                Button("Schließen") { model.pending = nil; model.notice = nil }
                    .accessibilityIdentifier("meeting.clear-pending")
                if let url = pending.joinURL { Link("Teams öffnen", destination: url) }
            }
            .buttonStyle(.link)
        }
    }

    @ViewBuilder private var confirmation: some View {
        if let result = model.created {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Label(result.recordAutomatically ? "Aufzeichnung bestätigt" : "Meeting erstellt",
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .fontWeight(.medium)
                        .accessibilityIdentifier("meeting.created")
                    Spacer()
                    Button { model.created = nil } label: {
                        Image(systemName: "xmark").padding(4).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Bestätigung schließen")
                    .accessibilityIdentifier("meeting.dismiss-confirmation")
                }
                if let receipt { Text(receipt).font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: 12) {
                    Link("Teams öffnen", destination: result.joinURL)
                        .accessibilityIdentifier("meeting.join")
                    Button("Link kopieren") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.joinURL.absoluteString, forType: .string)
                    }
                    .accessibilityIdentifier("meeting.copy-link")
                }
                .buttonStyle(.link)
            }
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("meeting.confirmation")
            .transition(reduceMotion ? .identity : .scale(scale: 0.97, anchor: .top).combined(with: .opacity))
        }
    }

    private var scheduleSummary: String {
        let date = inviteDate(draft.day, "EE d. MMM", calendar: calendar)
        let relative = context.dayLabel(draft.day)
        let day = ["heute", "morgen", "übermorgen"].contains(relative)
            ? "\(relative.capitalized), \(date)" : date
        return "\(day) · \(time.display(.start))–\(time.display(.end)) (\(time.display(.duration)))"
    }

    private var dayBusy: [(range: Range<Int>, title: String)] {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: draft.day) else { return [] }
        func minute(_ date: Date) -> Int {
            let time = calendar.dateComponents([.hour, .minute], from: date)
            return (time.hour ?? 0) * 60 + (time.minute ?? 0)
        }
        return busyTimes.compactMap { event in
            let interval = event.interval
            guard interval.start < tomorrow, interval.end > draft.day else { return nil }
            let start = interval.start <= draft.day ? 0 : minute(interval.start)
            let end = interval.end >= tomorrow ? 1440 : minute(interval.end)
            return start < end ? (start..<end, event.title) : nil
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private var conflicts: [(range: Range<Int>, title: String)] {
        guard let start = time.start, let end = time.end else { return [] }
        return dayBusy.filter { $0.range.overlaps(start..<end) }
    }

    private func rewrite(clearConfirmation: Bool = true) {
        if clearConfirmation { model.created = nil; model.notice = nil }
        suggestedPeople.removeAll { person in draft.selection.people.contains { $0.id == person.id } }
        request = nil
        parsing = false
        error = nil
        showFallbackHint = false
        timeError = nil
        sentence = draft.sentence(using: context, recordingDefault: model.recordNewMeetings)
    }

    private func chooseDay(_ day: Date) {
        guard day >= calendar.startOfDay(for: context.now) else { return }
        do { try time.checkCalendarDay(day, using: context) }
        catch {
            timeError = error.localizedDescription
            return
        }
        draft.day = day
        weekDay = day
        rewrite()
    }

    private func moveDay(_ count: Int) {
        if let day = calendar.date(byAdding: .day, value: count, to: draft.day) { chooseDay(day) }
    }

    private func moveWeek(_ count: Int) {
        let today = calendar.startOfDay(for: context.now)
        guard let day = calendar.date(byAdding: .day, value: count * 7, to: weekDay),
              let target = calendar.dateInterval(of: .weekOfYear, for: day),
              target.end > today else { return }
        let weekday = calendar.component(.weekday, from: draft.day)
        let candidate = calendar.date(byAdding: .day, value: (weekday + 5) % 7, to: target.start) ?? target.start
        chooseDay(max(today, candidate))
    }

    private func updateTime(_ candidate: InvitationTime) {
        do {
            try candidate.checkCalendarDay(draft.day, using: context)
            draft.minutes = candidate.start
            draft.duration = candidate.duration
            rewrite()
        } catch { timeError = error.localizedDescription }
    }

    private func editTime(_ field: InvitationTime.Field, _ text: String, _ step: Int) -> String {
        do { updateTime(try time.editing(field, text: text, step: step)) }
        catch { timeError = error.localizedDescription }
        return time.display(field)
    }

    private func parse(_ text: String, immediate: Bool) {
        sentence = text
        model.created = nil
        model.notice = nil
        error = nil
        showFallbackHint = false
        suggestedPeople = []
        parsing = true
        request = ParseRequest(sentence: text, immediate: immediate)
    }

    private func interpret(_ request: ParseRequest?) async {
        guard let request else { return }
        let input = request.sentence
        if input.isEmpty {
            draft = .init(day: calendar.startOfDay(for: context.now), recording: model.recordNewMeetings)
            timeError = nil
            weekDay = draft.day
            parsing = false
            return
        }
        parsing = true
        do {
            if !request.immediate { try await Task.sleep(for: .milliseconds(600)) }
            let presets = model.presets
            let context = context
            await model.waitForRecognition()
            try Task.checkCancellation()
            let recognition = model.recognition()
            let (fields, provider) = try await recognition.extract(input, context: context, presets: presets)
            try Task.checkCancellation()
            let previouslySelected = draft.selection.people
            let session = try await model.sentenceSession()
            var resolved = try await context.resolve(fields, presets: presets, search: session.service.search)
            for person in previouslySelected {
                if resolved.selection.chips.contains(where: {
                    if case .person(let picked) = $0 { return picked.id == person.id && picked.name == picked.email }
                    return false
                }) {
                    resolved.selection.remove(.person(person))
                    resolved.selection.add(.person(person))
                }
            }
            try Task.checkCancellation()
            guard self.request?.id == request.id else { return }
            try InvitationTime(start: resolved.minutes, duration: resolved.duration).checkCalendarDay(resolved.day, using: context)
            showFallbackHint = provider == .fallback && fields.date == nil && fields.time == nil &&
                fields.duration == nil && fields.attendees.isEmpty && fields.presets.isEmpty &&
                fields.exclusions.isEmpty && fields.recording == nil
            resolved.recording = resolved.recording ?? model.recordNewMeetings
            draft = resolved
            timeError = nil
            weekDay = resolved.day
            error = nil
            parsing = false
            let lookup = InviteSuggestions(sentence: input, recognized: fields, presets: presets)
            guard !lookup.terms.isEmpty else { return }
            let local = (try? session.store.recentInvitees()) ?? []
            let directory = (try? await session.service.searchNameParts(lookup.terms)) ?? []
            guard !Task.isCancelled, self.request?.id == request.id else { return }
            suggestedPeople = lookup.people(in: directory + local + presets.flatMap(\.people), excluding: draft.selection)
        } catch {
            if !Task.isCancelled, self.request?.id == request.id {
                self.error = error.localizedDescription
                showFallbackHint = error is UnsupportedSentenceSyntax
                parsing = false
            }
        }
    }

    private func loadBusyTimes() async {
        let week = week
        busyTimes = model.filledFixture ? UITestFixture.busyTimes(in: week) : []
        calendarError = false
        do {
            let events = try await model.busyTimes(in: week)
            guard !Task.isCancelled, self.week == week else { return }
            busyTimes = events
        } catch {
            if !Task.isCancelled, self.week == week { calendarError = true }
        }
    }

    private func send() {
        guard missingRequirement == nil, !model.busy, let minutes = draft.minutes,
              let start = try? context.start(day: draft.day, minutes: minutes) else { return }
        let outgoing = MeetingDraft(title: draft.title, start: start, duration: draft.duration,
                                    people: draft.selection.people, recordingMode: draft.recording == false ? .off : .videoAndTranscript)
        let summary = scheduleSummary
        let opening = model.openCount
        let senderGeneration = model.accountGeneration
        let sentSentence = sentence
        Task {
            guard senderGeneration == model.accountGeneration else { return }
            await model.create(outgoing)
            guard senderGeneration == model.accountGeneration else { return }
            if model.created != nil || model.pending != nil {
                let count = outgoing.people.count
                receipt = "\(summary) · \(count) \(count == 1 ? "Einladung" : "Einladungen")"
                if sentence != sentSentence {
                    model.created = nil
                    return
                }
                if !model.popoverIsOpen || model.openCount != opening { model.created = nil }
                draft = .init(day: calendar.startOfDay(for: context.now), recording: model.recordNewMeetings)
                weekDay = draft.day
                suggestedPeople = []
                rewrite(clearConfirmation: false)
                sentence = ""
                focus = .sentence
            }
        }
    }
}

private struct RecordingStamp: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .padding(.horizontal, 7).padding(.vertical, 4)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(lineWidth: 1.4) }
                .rotationEffect(.degrees(-5))
                .foregroundStyle(configuration.isOn ? Color.red : Color.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "Ein" : "Aus")
        .help("Automatische Aufnahme und Transkription umschalten")
    }
}
