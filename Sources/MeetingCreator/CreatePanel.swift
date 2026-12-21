import AppKit
import MeetingCore
import SwiftUI

struct CreatePanel: View {
    private enum Focus: Hashable { case title, week }

    private struct ParseRequest: Identifiable {
        let id = UUID()
        let sentence: String
        let immediate: Bool
        let generation: Int
    }

    private struct CalendarRequest: Equatable {
        let start: Date
        let accountGeneration: Int
    }

    let model: MenuModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: Focus?
    @State private var titleRowWidth: CGFloat = 382
    @State private var stampWidth: CGFloat = 90
    @State private var draft: SentenceResolution
    @State private var sentence: String
    @State private var sentenceFocused = false
    @State private var sentenceFocusRequest = 0
    @State private var request: ParseRequest?
    @State private var resolvedSentence: String?
    @State private var parsing = false
    @State private var error: String?
    @State private var progress = RecognitionProgress()
    @State private var draftAccount: MeetingAccount?
    @State private var previewReady = false
    @State private var appleUsed = false
    @State private var manualAfterFailure = false
    @State private var confirmSender = false
    @State private var started = false
    @State private var corrections: Set<String> = []
    @State private var flashID = UUID()

    private var hasAnalysis: Bool {
        request != nil || progress.quick != .waiting || progress.detailed != .waiting
    }
    private var unverified: Bool { progress.detailed == .failed && previewReady }
    private var sender: MeetingAccount? { draftAccount ?? model.activeAccount }
    @State private var calendarError = false
    @State private var timeError: String?
    @State private var busyTimes: [CalendarBusyTime] = []
    @State private var weekDay: Date
    @State private var receipt: String?

    private var context: MeetingSentence { MeetingSentence() }
    private var calendar: Calendar { context.calendar }
    private var week: DateInterval { calendar.dateInterval(of: .weekOfYear, for: weekDay)! }
    private var time: InvitationTime { InvitationTime(start: draft.minutes, duration: draft.duration) }

    init(model: MenuModel, sentenceFixture: SentenceFixture? = nil) {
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
        let pendingFixture = model.recognitionFixture == .waiting || model.recognitionFixture == .running
        _draft = State(initialValue: pendingFixture ? SentenceResolution(day: today, recording: model.recordNewMeetings) : draft)
        _weekDay = State(initialValue: draft.day)
        if model.filledFixture, let week = context.calendar.dateInterval(of: .weekOfYear, for: draft.day) {
            _busyTimes = State(initialValue: UITestFixture.busyTimes(in: week))
        }
        let initialSentence = model.filledFixture ? draft.sentence(using: context, recordingDefault: model.recordNewMeetings) : ""
        _sentence = State(initialValue: sentenceFixture?.text ?? initialSentence)
        if let fixture = model.recognitionFixture {
            _progress = State(initialValue: fixture.progress)
            _previewReady = State(initialValue: fixture == .preview || fixture == .failed)
            _parsing = State(initialValue: fixture == .running || fixture == .preview)
            if fixture == .corrected { _corrections = State(initialValue: ["title", "time"]) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            sentenceField
            card.disabled(parsing)
            sendSummary
            confirmation
            if unverified || appleUsed || manualAfterFailure {
                Label(appleUsed ? "Apple Intelligence (Notlösung, ungenau). Prüfe den Entwurf vor dem Senden."
                      : (unverified ? "Claude Code ist ausgefallen. Prüfe den Jev-Entwurf vor dem Senden."
                         : "Claude Code ist ausgefallen. Prüfe den manuell ausgefüllten Entwurf vor dem Senden."),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.primary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.yellow.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("recognition.warning")
            }
            sendButton
        }
        .onChange(of: model.recordNewMeetings) {
            if sentence.isEmpty { draft.recording = model.recordNewMeetings }
        }
        .onChange(of: model.recognitionOptions) {
            if parsing { editSentence(sentence) }
        }
        .task(id: request?.id) { await interpret(request) }
        .onChange(of: model.accountGeneration) {
            if request?.generation != model.accountGeneration {
                request = nil
                parsing = false
            }
            receipt = nil
            error = nil
        }
        .task(id: CalendarRequest(start: week.start, accountGeneration: model.accountGeneration)) { await loadBusyTimes() }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: model.created?.eventID)
    }

    private var sentenceField: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "text.cursor").foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                    .frame(width: 14, height: SentenceScrollView.lineHeight)
                SentenceField(value: sentence, focusRequest: model.openCount + sentenceFocusRequest, isActive: model.page == .meeting,
                              onEdit: { if sentence != $0 { editSentence($0) } },
                              onFocus: { sentenceFocused = $0 }, onSubmit: submitSentence, onSend: send)
            }
            .padding(10)
            .modifier(InputSurface(focused: sentenceFocused))
            HStack(spacing: 9) {
                if model.accounts.count > 1 {
                    SenderMenu(model: model, selected: sender) { account in
                        draftAccount = account
                        Task { _ = await model.selectAccount(account) }
                    }
                    .disabled(parsing)
                }
                Spacer(minLength: 0)
                indicator("Schnell", image: "bolt", state: progress.quick)
                indicator("Ausführlich", image: "magnifyingglass", state: progress.detailed)
            }
        }
    }

    private func indicator(_ name: String, image: String, state: RecognitionPhase) -> some View {
        let status: String
        let color: Color
        switch state {
        case .waiting: status = "Wartet"; color = .secondary
        case .running: status = "Läuft"; color = .accentColor
        case .done: status = "Fertig"; color = .green
        case .failed: status = "Fehler"; color = .orange
        case .skipped: status = "Übersprungen"; color = .secondary
        }
        return HStack(spacing: 3) {
            Image(systemName: image)
            Text(name)
            Group {
                switch state {
                case .running: ProgressView().controlSize(.mini).scaleEffect(0.7)
                case .done: Image(systemName: "checkmark")
                case .failed: Image(systemName: "exclamationmark.circle")
                case .waiting, .skipped: Image(systemName: "minus").opacity(0.55)
                }
            }.frame(width: 12, height: 12)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name): \(status)")
        .accessibilityIdentifier(name == "Schnell" ? "recognition.quick" : "recognition.detailed")
        .help("\(name): \(status)")
    }

    private func flash(_ key: String) -> some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(Color.accentColor.opacity(corrections.contains(key) ? 0.19 : 0))
            .allowsHitTesting(false)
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
                .background(flash("time"))
            Divider()
            PeoplePicker(model: model, selection: Binding(get: { draft.selection }, set: {
                draft.selection = $0
                rewrite()
            }), accessibilityScope: "attendees", includePresets: true,
                          initiallyExpanded: model.filledFixture ? ["team alle"] : [])
                .background(flash("people"))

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
            .background(flash("title"))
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
            .background(flash("recording"))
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
            if let account = sender {
                Label("Von \(model.accountLabel(account))", systemImage: "person.crop.circle")
                    .fontWeight(.semibold)
                    .background(flash("sender"))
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
                Label("Nur für dich", systemImage: "person")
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
        if let message = error ?? model.notice {
            Label(message, systemImage: "exclamationmark.circle")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(error == nil ? "app.notice" : "sentence.error")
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

    private func personChoice(_ person: Person, origin: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                InviteAvatars(people: [person])
                VStack(alignment: .leading, spacing: 0) {
                    Text(person.name).fontWeight(.medium)
                    Text(person.email).font(.caption2).foregroundStyle(.secondary)
                    if !origin.isEmpty { Text(origin).font(.caption2).foregroundStyle(.secondary) }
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
        if parsing { return "Analyse läuft …" }
        if hasAnalysis && !progress.canSend && !manualAfterFailure { return "Kein freigegebener Entwurf verfügbar." }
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
        let style = AppIdentity.dateStyle(timeZone: calendar.timeZone).weekday(.abbreviated).day().month(.abbreviated)
        let date = draft.day.formatted(style)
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
        if clearConfirmation && progress.detailed == .failed && !previewReady {
            manualAfterFailure = true
        }
        if clearConfirmation { model.created = nil; model.notice = nil }
        request = nil
        parsing = false
        started = false
        confirmSender = false
        error = nil
        timeError = nil
        sentence = draft.sentence(using: context, recordingDefault: model.recordNewMeetings)
        resolvedSentence = sentence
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

    private func editSentence(_ text: String) { parse(text, immediate: false) }

    private func submitSentence() {
        guard !model.busy else { return }
        if resolvedSentence == sentence, !parsing {
            confirmAnalyzedSender()
        } else if started && parsing {
            confirmSender = true
        } else {
            parse(sentence, immediate: true)
            confirmSender = true
        }
    }

    private func confirmAnalyzedSender() {
        guard !unverified, !appleUsed, let selected = draftAccount, selected != model.activeAccount else { return }
        Task { _ = await model.selectAccount(selected) }
    }

    private func parse(_ text: String, immediate: Bool) {
        sentence = text
        model.created = nil
        model.notice = nil
        error = nil
        timeError = nil
        corrections = []
        progress = RecognitionProgress()
        previewReady = false
        appleUsed = false
        manualAfterFailure = false
        draftAccount = nil
        resolvedSentence = nil
        confirmSender = false
        started = false
        parsing = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if parsing {
            request = ParseRequest(sentence: text, immediate: immediate, generation: model.accountGeneration)
        } else {
            request = nil
            draft = .init(day: calendar.startOfDay(for: context.now), recording: model.recordNewMeetings)
            weekDay = draft.day
        }
    }

    private func interpret(_ request: ParseRequest?) async {
        guard let request else { return }
        do {
            if !request.immediate { try await Task.sleep(for: .milliseconds(200)) }
            try Task.checkCancellation()
            started = true
            let input = request.sentence
            let catalog = model.recognitionCatalog(included: draft.selection.people)
            let context = context
            let session = Task { try await model.sentenceSession() }
            defer { session.cancel() }
            let quick: RecognitionPipeline.Analyze? = if let jev = model.jevAnalyzer() {
                { try await jev.analyze(input, context: context, catalog: catalog) }
            } else { nil }
            await model.waitForRecognition()
            try Task.checkCancellation()
            let detailed: RecognitionPipeline.Analyze? = if model.isFixture {
                { try RecognitionFixture.analyze(input, context: context, catalog: catalog) }
            } else if let claude = model.warmClaude {
                { try await claude.analyze(input, context: context, catalog: catalog) }
            } else { nil }
            let apple: RecognitionPipeline.Analyze? = if !model.isFixture && model.recognitionOptions.appleEnabled && OnDeviceSentence.isAvailable {
                { try await OnDeviceSentence.analyze(input, context: context, catalog: catalog) }
            } else { nil }
            try await RecognitionPipeline.run(quick: quick, detailed: detailed, apple: apple) { event in
                try Task.checkCancellation()
                guard self.request?.id == request.id, model.accountGeneration == request.generation else {
                    throw CancellationError()
                }
                switch event {
                case .phase(let quick, let phase):
                    if quick { progress.quick = phase }
                    else { progress.detailed = phase }
                case .preview(let meeting):
                    try await apply(meeting, for: request, context: context, catalog: catalog, session: session, final: false)
                    previewReady = true
                case .final(let meeting, let apple):
                    try await apply(meeting, for: request, context: context, catalog: catalog, session: session, final: true)
                    appleUsed = apple
                }
            }
            guard self.request?.id == request.id else { return }
            if progress.quick == .running { progress.quick = .skipped }
            parsing = false
            started = false
            resolvedSentence = input
            self.request = nil
            if !progress.canSend {
                error = "Die Analyse konnte keinen gültigen Entwurf erstellen. Du kannst Titel, Zeit und Personen von Hand wählen."
            }
            if confirmSender { confirmAnalyzedSender() }
        } catch {
            if !Task.isCancelled, self.request?.id == request.id {
                self.error = error.localizedDescription
                parsing = false
                started = false
                progress.detailed = .failed
            }
        }
    }

    private func apply(_ meeting: RecognizedMeeting, for request: ParseRequest, context: MeetingSentence,
                       catalog: RecognitionCatalog, session: Task<Session, any Error>, final: Bool) async throws {
        let search: @Sendable (String) async throws -> [Person]
        if let account = meeting.account, account != model.activeAccount {
            if meeting.fields.attendees.contains(where: { !Person.isAddress($0) }) {
                let target = try await model.sentenceSession(for: account)
                search = target.search
            } else { search = { _ in [] } }
        } else if meeting.fields.attendees.contains(where: { !Person.isAddress($0) }) {
            let active = try await session.value
            search = active.search
        } else { search = { _ in [] } }
        var result = try await context.resolve(meeting.fields, presets: catalog.presets,
                                               knownPeople: meeting.knownPeople, search: search)
        try InvitationTime(start: result.minutes, duration: result.duration).checkCalendarDay(result.day, using: context)
        try Task.checkCancellation()
        guard self.request?.id == request.id, request.generation == model.accountGeneration else { throw CancellationError() }
        result.recording = result.recording ?? model.recordNewMeetings
        if final && previewReady {
            var changes: Set<String> = []
            if result.title != draft.title { changes.insert("title") }
            if result.day != draft.day || result.minutes != draft.minutes || result.duration != draft.duration { changes.insert("time") }
            if result.selection.chips.map(\.id) != draft.selection.chips.map(\.id) ||
                result.selection.people.map(\.id) != draft.selection.people.map(\.id) { changes.insert("people") }
            if result.recording != draft.recording { changes.insert("recording") }
            if (meeting.account ?? model.activeAccount) != sender { changes.insert("sender") }
            corrections = changes
            let id = UUID()
            flashID = id
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                guard flashID == id else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { corrections = [] }
            }
        }
        draftAccount = meeting.account
        draft = result
        weekDay = result.day
        timeError = nil
        error = nil
    }

    private func loadBusyTimes() async {
        let week = week
        let generation = model.accountGeneration
        busyTimes = model.filledFixture ? UITestFixture.busyTimes(in: week) : []
        calendarError = false
        do {
            let events = try await model.busyTimes(in: week)
            guard !Task.isCancelled, self.week == week, generation == model.accountGeneration else { return }
            busyTimes = events
        } catch {
            if !Task.isCancelled, self.week == week, generation == model.accountGeneration { calendarError = true }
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
        let targetAccount = sender
        let sentSentence = sentence
        Task {
            guard senderGeneration == model.accountGeneration else { return }
            await model.create(outgoing, account: targetAccount)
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
                progress = RecognitionProgress()
                previewReady = false
                appleUsed = false
                manualAfterFailure = false
                rewrite(clearConfirmation: false)
                sentence = ""
                sentenceFocusRequest += 1
            }
        }
    }
}

struct SenderMenu: View {
    let model: MenuModel
    let selected: MeetingAccount?
    let choose: (MeetingAccount) -> Void

    var body: some View {
        Menu {
            ForEach(model.accounts, id: \.selection) { account in
                Button { choose(account) } label: {
                    if account.selection == selected?.selection {
                        Label(model.accountLabel(account), systemImage: "checkmark")
                    } else {
                        Text(model.accountLabel(account))
                    }
                }
            }
        } label: {
            if let account = selected {
                Label("als \(model.accountAlias(account))", systemImage: "person.crop.circle")
                    .lineLimit(1)
            } else {
                Text("Absender wählen")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .font(.system(size: 12, weight: .semibold))
        .disabled(model.busy || model.restoring)
        .help("Konto wählen oder den Satz mit „als <Konto>“ abschließen und Return drücken.")
        .accessibilityIdentifier("meeting.sender-picker")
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
