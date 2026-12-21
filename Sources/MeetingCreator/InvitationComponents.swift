import AppKit
import MeetingCore
import SwiftUI

struct WeekStrip: View {
    let calendar: Calendar
    let today: Date
    let week: DateInterval
    let selected: Date
    let busy: [DateInterval]
    let select: (Date) -> Void
    let navigate: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("KW \(calendar.component(.weekOfYear, from: week.start))")
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("week.number")
                Text(range).foregroundStyle(.secondary)
                    .accessibilityIdentifier("week.range")
                Spacer()
                arrow(-1, "chevron.left", "Vorherige Woche", "previous")
                arrow(1, "chevron.right", "Nächste Woche", "next")
            }
            .font(.caption)
            HStack(spacing: 4) {
                ForEach(0..<7) { index in
                    if let day = calendar.date(byAdding: .day, value: index, to: week.start),
                       let end = calendar.date(byAdding: .day, value: 1, to: day) {
                        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: day).day ?? -1
                        DayTile(day: day, calendar: calendar,
                                relative: (0...2).contains(offset) ? ["Heute", "Morgen", "Übermorgen"][offset] : nil,
                                selected: offset >= 0 && calendar.isDate(day, inSameDayAs: selected),
                                past: offset < 0, busy: busy.contains { $0.start < end && $0.end > day }) { select(day) }
                            .accessibilityIdentifier("week.day.\(index)")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Wochenstreifen")
        .accessibilityIdentifier("meeting.week")
    }

    private var range: String {
        let last = calendar.date(byAdding: .day, value: -1, to: week.end) ?? week.start
        let style = AppIdentity.dateStyle(timeZone: calendar.timeZone)
        let shortDate = style.day().month(.abbreviated)
        let first = calendar.isDate(week.start, equalTo: last, toGranularity: .month)
            ? "\(week.start.formatted(style.day()))." : week.start.formatted(shortDate)
        return "\(first) bis \(last.formatted(shortDate))"
    }

    private func arrow(_ delta: Int, _ icon: String, _ label: String, _ id: String) -> some View {
        Button { navigate(delta) } label: { Image(systemName: icon).frame(width: 19, height: 17) }
            .buttonStyle(.plain)
            .disabled(delta < 0 && week.start <= calendar.startOfDay(for: today))
            .accessibilityLabel(label)
            .accessibilityIdentifier("week.\(id)")
    }
}

private struct DayTile: View {
    let day: Date
    let calendar: Calendar
    let relative: String?
    let selected: Bool
    let past: Bool
    let busy: Bool
    let choose: () -> Void

    var body: some View {
        let style = AppIdentity.dateStyle(timeZone: calendar.timeZone)
        Button(action: choose) {
            VStack(spacing: 1) {
                Text(day.formatted(style.weekday(.abbreviated)).trimmingCharacters(in: CharacterSet(charactersIn: ".")))
                    .font(.system(size: 10, weight: .medium))
                Text(day.formatted(style.day()))
                    .font(.system(size: 16, weight: .semibold)).monospacedDigit()
                Text(relative ?? " ").font(.system(size: 8))
                    .lineLimit(1).minimumScaleFactor(0.65)
                Circle().fill(busy ? (selected ? Color.white : Color.accentColor) : .clear)
                    .frame(width: 4, height: 4)
            }
            .foregroundStyle(selected ? .white : .primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(selected ? Color.accentColor : .primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(past ? 0.42 : 1)
        .disabled(past)
        .accessibilityLabel(day.formatted(style.weekday(.wide).day().month(.wide)))
        .accessibilityValue([relative, selected ? "Ausgewählt" : nil, busy ? "Termine vorhanden" : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct TimeBand: View {
    private struct WindowDrag {
        let target: TimeBandGesture
        let original: InvitationTime
        let pressedMinute: Int
        let originMinute: CGFloat
        let originX: CGFloat
        let width: CGFloat
        var x: CGFloat
        var moved = false
    }

    let time: InvitationTime
    let initialViewport: TimeBandViewport
    let busy: [Range<Int>]
    let fixtureDragging: Bool
    let moveDay: (Int) -> Void
    let update: (InvitationTime) -> Void
    let edit: (InvitationTime.Field, String, Int) -> String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewport: TimeBandViewport
    @State private var windowDrag: WindowDrag?
    @GestureState private var dragging = false
    @FocusState private var bandFocused: Bool

    init(time: InvitationTime, initialViewport: TimeBandViewport, busy: [Range<Int>], fixtureDragging: Bool,
         moveDay: @escaping (Int) -> Void, update: @escaping (InvitationTime) -> Void,
         edit: @escaping (InvitationTime.Field, String, Int) -> String) {
        self.time = time
        self.initialViewport = initialViewport
        self.busy = busy
        self.fixtureDragging = fixtureDragging
        self.moveDay = moveDay
        self.update = update
        self.edit = edit
        _viewport = State(initialValue: initialViewport.revealing(time))
    }

    private var range: Range<Int> { viewport.range }
    private var activeDrag: TimeBandGesture? { fixtureDragging ? .trailing : windowDrag?.target }

    private var visibleSelection: Range<Int>? {
        guard let start = time.start, let end = time.end else { return nil }
        let lower = max(start, range.lowerBound)
        let upper = min(end, range.upperBound)
        return lower < upper ? lower..<upper : nil
    }

    private var edgeDirection: Int {
        guard let drag = windowDrag, drag.moved else { return 0 }
        if drag.x <= 14, drag.x < drag.originX - 2 { return -1 }
        if drag.x >= drag.width - 14, drag.x > drag.originX + 2 { return 1 }
        return 0
    }

    private var highlighted: Set<InvitationTime.Field> {
        switch activeDrag {
        case .leading: [.start]
        case .trailing: [.end, .duration]
        case .move, .empty: [.start, .end]
        case nil: []
        }
    }

    private static let arrowGap: CGFloat = 10

    var body: some View {
        HStack(alignment: .bottom, spacing: Self.arrowGap) {
            panButton(-1)
            GeometryReader { proxy in
                let scale = TimeBandScale(viewport: viewport, width: proxy.size.width)
                VStack(spacing: 4) {
                    VStack(spacing: 0) {
                        flag(scale: scale)
                        track(scale: scale)
                    }
                    .frame(height: 88, alignment: .top)
                    axis(scale: scale)
                }
            }
            .frame(height: 114)
            panButton(1)
        }
        .onChange(of: dragging) { if !dragging { windowDrag = nil } }
        .onChange(of: initialViewport) { show(initialViewport.revealing(time)) }
        .onChange(of: time) {
            guard windowDrag == nil else { return }
            show(time.start == nil ? initialViewport : viewport.revealing(time))
        }
        .task(id: edgeDirection) { await scrollAtDragEdge(edgeDirection) }
    }

    private func flag(scale: TimeBandScale) -> some View {
        let width = scale.width
        let start = time.start ?? (range.lowerBound + 180)
        let end = time.end ?? start
        let x = switch activeDrag {
        case .leading: scale.x(at: start)
        case .trailing: scale.x(at: end)
        default: (scale.x(at: start) + scale.x(at: end)) / 2
        }
        let flagWidth = min(276, width)
        let offset = min(max(0, x - flagWidth / 2), width - flagWidth)
        return TimeFlag(time: time, highlighted: highlighted, pointer: min(max(10, x - offset), flagWidth - 10), edit: edit)
            .frame(width: flagWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: offset)
            .zIndex(1)
    }

    private func track(scale: TimeBandScale) -> some View {
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.06))
            Canvas { context, size in
                var ticks = Path()
                for tick in scale.ticks {
                    ticks.move(to: CGPoint(x: tick.x, y: 0))
                    ticks.addLine(to: CGPoint(x: tick.x, y: size.height))
                }
                context.stroke(ticks, with: .color(.secondary.opacity(0.16)))
                for event in busy {
                    let lower = max(event.lowerBound, range.lowerBound)
                    let upper = min(event.upperBound, range.upperBound)
                    guard lower < upper else { continue }
                    let rect = CGRect(x: scale.x(at: lower), y: 5,
                                      width: scale.x(at: upper) - scale.x(at: lower), height: size.height - 10)
                    var clipped = context
                    let area = Path(roundedRect: rect, cornerRadius: 4)
                    clipped.clip(to: area)
                    clipped.fill(area, with: .color(.secondary.opacity(0.14)))
                    var hatch = Path()
                    for x in stride(from: rect.minX - rect.height, through: rect.maxX, by: 5) {
                        hatch.move(to: CGPoint(x: x, y: rect.maxY))
                        hatch.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                    }
                    clipped.stroke(hatch, with: .color(.secondary.opacity(0.42)))
                }
            }
            .allowsHitTesting(false)
            selection(scale: scale)
        }
        .frame(width: scale.width, height: 36, alignment: .leading)
        .coordinateSpace(name: "time-band")
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(drag(scale: scale))
        .background {
            TimeBandWheel { delta, precise in
                guard scale.width > 0 else { return }
                let minutes = (precise ? scale.minute(at: -delta) - CGFloat(viewport.start) : -delta * 30).rounded()
                show(viewport.shifted(by: Int(min(max(minutes, -1440), 1440))), animated: !precise)
            }
            .allowsHitTesting(false)
        }
        .modifier(BandAccessibility(time: time, range: range, busyCount: busy.count, adjust: adjust))
        .focusable()
        .focused($bandFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            switch press.key {
            case .upArrow: moveDay(-1)
            case .downArrow: moveDay(1)
            default:
                let change = press.key == .leftArrow ? -15 : 15
                let start = time.start ?? initialViewport.start
                if press.modifiers.contains(.shift) {
                    adjust(start, time.duration + change)
                } else {
                    adjust(start + change, time.duration)
                }
            }
            return .handled
        }
    }

    @ViewBuilder private func selection(scale: TimeBandScale) -> some View {
        if let visible = visibleSelection, let start = time.start, let end = time.end {
            let blockWidth = self.blockWidth(visible, scale: scale)
            let overlap = busy.contains { $0.overlaps(start..<end) }
            RoundedRectangle(cornerRadius: 5)
                .fill(overlap ? Color.orange : Color.accentColor)
                .overlay {
                    HStack(spacing: 0) {
                        if start == visible.lowerBound { handle(.leading, blockWidth: blockWidth) }
                        Spacer(minLength: 0)
                        if end == visible.upperBound { handle(.trailing, blockWidth: blockWidth) }
                    }
                }
                .frame(width: blockWidth, height: 28)
                .offset(x: scale.x(at: visible.lowerBound))
        }
    }

    private func blockWidth(_ visible: Range<Int>, scale: TimeBandScale) -> CGFloat {
        max(4, scale.x(at: visible.upperBound) - scale.x(at: visible.lowerBound))
    }
    private func handleWidth(in blockWidth: CGFloat) -> CGFloat { min(9, blockWidth / 3) }

    private func target(at x: CGFloat, scale: TimeBandScale) -> TimeBandGesture {
        guard let visible = visibleSelection else { return .empty }
        let block = blockWidth(visible, scale: scale)
        let xInBlock = x - scale.x(at: visible.lowerBound)
        guard (0..<block).contains(xInBlock) else { return .empty }
        let handle = handleWidth(in: block)
        if time.start == visible.lowerBound, xInBlock < handle { return .leading }
        if time.end == visible.upperBound, xInBlock >= block - handle { return .trailing }
        return .move
    }

    private func axis(scale: TimeBandScale) -> some View {
        let labelWidth: CGFloat = 18
        return ZStack {
            ForEach(scale.labels(labelWidth: labelWidth, gutter: Self.arrowGap), id: \.minute) { label in
                Text("\(label.minute / 60)")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: labelWidth)
                    .position(x: label.x, y: 11)
            }
        }
        .frame(width: scale.width, height: 22)
        // The canvas redraws ticks at the new positions without interpolation.
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }

    private func panButton(_ direction: Int) -> some View {
        let next = viewport.shifted(by: direction * 60)
        let earlier = direction < 0
        return Button { show(next) } label: {
            Image(systemName: earlier ? "chevron.left" : "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(.primary.opacity(0.06), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(next == viewport)
        .opacity(next == viewport ? 0.35 : 1)
        .accessibilityLabel(earlier ? "Frühere Uhrzeiten anzeigen" : "Spätere Uhrzeiten anzeigen")
        .accessibilityIdentifier(earlier ? "time.band.earlier" : "time.band.later")
    }

    private func show(_ next: TimeBandViewport, animated: Bool = true) {
        guard next != viewport else { return }
        withAnimation(animated && !reduceMotion ? .easeOut(duration: 0.18) : nil) { viewport = next }
    }

    private func adjust(_ start: Int, _ duration: Int) { update(InvitationTime(start: start, duration: duration)) }

    private func handle(_ target: TimeBandGesture, blockWidth: CGFloat) -> some View {
        Capsule().fill(activeDrag == target ? Color.yellow : .white.opacity(0.85)).frame(width: 2, height: 13)
            .frame(width: handleWidth(in: blockWidth), height: 28)
    }

    private func drag(scale: TimeBandScale) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("time-band"))
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                guard scale.width > 0 else { return }
                bandFocused = true
                let origin = scale.minute(at: min(max(0, value.startLocation.x), scale.width))
                var state = windowDrag ?? WindowDrag(target: target(at: value.startLocation.x, scale: scale), original: time,
                                                      pressedMinute: Int(origin.rounded()), originMinute: origin,
                                                      originX: value.startLocation.x, width: scale.width, x: value.location.x)
                state.x = value.location.x
                state.moved = state.moved || abs(value.translation.width) >= 4
                windowDrag = state
                if state.moved { adjustWindow(state) }
            }
            .onEnded { value in
                defer { windowDrag = nil }
                guard let windowDrag, windowDrag.target == .empty, !windowDrag.moved,
                      abs(value.translation.width) < 4, abs(value.translation.height) < 4 else { return }
                update(TimeBandGesture.empty.applying(to: time, at: windowDrag.pressedMinute, delta: nil))
            }
    }

    private func adjustWindow(_ drag: WindowDrag) {
        let scale = TimeBandScale(viewport: viewport, width: drag.width)
        let x = min(max(0, drag.x), drag.width)
        let delta = Int((scale.minute(at: x) - drag.originMinute).rounded())
        update(drag.target.applying(to: drag.original, at: drag.pressedMinute, delta: delta))
    }

    private func scrollAtDragEdge(_ direction: Int) async {
        guard direction != 0 else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(95)) }
            catch { return }
            guard let windowDrag, edgeDirection == direction else { return }
            let next = viewport.shifted(by: direction * 15)
            guard next != viewport else { return }
            show(next, animated: false)
            adjustWindow(windowDrag)
        }
    }

}

private func bandClock(_ minute: Int) -> String { minute == 1440 ? "24:00" : MeetingSentence.clock(minute) }

private struct TimeBandWheel: NSViewRepresentable {
    let pan: (CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> WheelView {
        let view = WheelView()
        view.identifier = NSUserInterfaceItemIdentifier("time.band.track")
        return view
    }
    func updateNSView(_ view: WheelView, context: Context) { view.pan = pan }
    static func dismantleNSView(_ view: WheelView, coordinator: ()) { view.stopMonitoring() }

    final class WheelView: NSView {
        var pan: ((CGFloat, Bool) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                let x = event.scrollingDeltaX
                let y = event.scrollingDeltaY
                if event.hasPreciseScrollingDeltas, abs(x) <= abs(y) { return event }
                let delta = x == 0 ? y : x
                guard delta.isFinite, delta != 0 else { return event }
                self.pan?(delta, event.hasPreciseScrollingDeltas)
                return nil
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }
    }
}

private struct BandAccessibility: ViewModifier {
    let time: InvitationTime
    let range: Range<Int>
    let busyCount: Int
    let adjust: (Int, Int) -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Zeitband, \(busyCount) belegte Zeiträume")
            .accessibilityValue("\(bandClock(range.lowerBound))–\(bandClock(range.upperBound)) sichtbar. " +
                (time.start.map { _ in "\(time.display(.start)) bis \(time.display(.end)), \(time.display(.duration))" }
                 ?? "Uhrzeit fehlt"))
            .accessibilityIdentifier("meeting.time-band")
            .accessibilityHint("Pfeile ändern den Beginn um 15 Minuten. Mit Umschalttaste änderst du die Dauer.")
            .accessibilityAdjustableAction { direction in
                adjust((time.start ?? range.lowerBound) + (direction == .increment ? 15 : -15), time.duration)
            }
            .accessibilityAction(named: Text("Dauer um 15 Minuten verlängern")) {
                adjust(time.start ?? range.lowerBound, time.duration + 15)
            }
            .accessibilityAction(named: Text("Dauer um 15 Minuten verkürzen")) {
                adjust(time.start ?? range.lowerBound, time.duration - 15)
            }
    }
}

struct InvitationActionButton: View {
    let label: String
    let shortcut: KeyEquivalent
    let hint: String
    let unavailable: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if !unavailable { Spacer(minLength: 0) }
                Text(label).fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(hint).font(.caption.monospaced())
                    .opacity(0.78)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .modifier(InvitationActionStyle(unavailable: unavailable))
        .keyboardShortcut(shortcut, modifiers: .command)
        .disabled(unavailable)
    }
}

private struct InvitationActionStyle: ViewModifier {
    let unavailable: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if unavailable {
            content.buttonStyle(UnavailableSendStyle())
        } else {
            content.buttonStyle(ReadySendStyle())
        }
    }
}

private struct ReadySendStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        let label = configuration.label
            .foregroundStyle(.white)
            .background(Color(red: 0.13, green: 0.17, blue: 0.25), in: shape)
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.82 : 1)
        if #available(macOS 26, *) {
            label.glassEffect(.clear.interactive(), in: shape)
        } else {
            label
        }
    }
}

private struct UnavailableSendStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.secondary)
            .background {
                RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.22))
            }
    }
}


struct AttendeeSummaryText: View {
    let summary: AttendeeSummary
    @State private var width: CGFloat?

    var body: some View {
        let font = NSFont.preferredFont(forTextStyle: .callout, options: [:])
        let text = width.map { width in
            let bounds = CGSize(width: max(1, width), height: CGFloat.greatestFiniteMagnitude)
            let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            let attributes: [NSAttributedString.Key: Any] = [.font: font]
            let limit = ("A\nA" as NSString).boundingRect(with: bounds, options: options, attributes: attributes).height
            return summary.fitting { candidate in
                let size = (candidate as NSString).boundingRect(with: bounds, options: options, attributes: attributes).size
                return size.height <= limit && size.width <= bounds.width
            }
        } ?? summary.fullText
        Text(verbatim: text)
            .font(Font(font))
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .accessibilityLabel(summary.fullText)
    }
}

struct InviteAvatars: View {
    let people: [Person]

    var body: some View {
        HStack(spacing: -3) {
            ForEach(people.prefix(3)) { person in
                Text(person.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased())
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 19, height: 19)
                    .background(Color.accentColor.opacity(0.24), in: Circle())
            }
        }
        .accessibilityHidden(true)
    }
}
