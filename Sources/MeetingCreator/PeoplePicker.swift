import AppKit
import MeetingCore
import SwiftUI

struct PeoplePicker: View {
    let model: MenuModel
    @Binding var selection: PeopleSelection
    let accessibilityScope: String
    var includePresets = false
    var showPersonAvatars = false
    var initiallyExpanded: Set<String> = []
    @Environment(\.timeBandFixture) private var timeBandFixture
    @State private var expanded: Set<String> = []
    @State private var query = ""
    @State private var matches: [DirectoryMatch] = []
    @State private var matchedTerm: String?
    @State private var matchedGeneration: Int?
    @State private var searchStatus: String?
    @State private var focused = false
    @State private var focusRequest = 0
    @State private var highlighted = 0

    private struct Search: Equatable {
        let term: String
        let generation: Int
        let scope: DirectoryScope
    }

    var body: some View {
        let search = Search(term: term, generation: model.accountGeneration, scope: model.directoryScope)
        VStack(alignment: .leading, spacing: 6) {
            ChipFlow {
                ForEach(selection.chips) { chip in
                    InviteChipView(chip: chip, accessibilityScope: accessibilityScope,
                                   excluded: selection.presetPeople.filter(selection.isExcluded).map(\.id),
                                   expanded: isExpanded(chip), showPersonAvatar: showPersonAvatars,
                                   expand: { toggleExpansion(chip) },
                                   remove: { selection.remove(chip) })
                }
                HStack(spacing: 5) {
                    Image(systemName: "plus").font(.caption.weight(.medium))
                        .foregroundStyle(focused ? Color.accentColor : .secondary)
                        .accessibilityHidden(true)
                    PeopleSearchField(query: $query, focused: $focused, focusRequest: focusRequest,
                                      identifier: "\(accessibilityScope).search",
                                      label: includePresets ? "Person oder Gruppe hinzufügen" : "Person hinzufügen",
                                      submit: submit, move: moveHighlight, cancel: { query = "" },
                                      removeLast: { selection.removeLast() })
                        .frame(width: inputWidth, height: 18)
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .modifier(InputSurface(focused: focused, token: true))
                .contentShape(Capsule())
                .onTapGesture { if !focused { focusRequest += 1 } }
            }

            ForEach(selection.chips) { chip in
                if case .preset(let preset) = chip, expanded.contains(preset.id) {
                    ChipFlow {
                        ForEach(preset.people) { person in
                            let excluded = selection.isExcluded(person)
                            Button {
                                selection.setExcluded(person, !excluded)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(person.name).strikethrough(excluded)
                                    Image(systemName: excluded ? "arrow.uturn.backward" : "xmark")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .modifier(PillSurface(color: .secondary))
                                .opacity(excluded ? 0.65 : 1)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(excluded ? "\(person.name) wieder einladen" : "\(person.name) ausladen")
                            .accessibilityIdentifier("\(accessibilityScope).member.\(preset.id).\(person.id)")
                        }
                    }
                    .padding(.leading, 8)
                }
            }

            if !suggestions.isEmpty {
                VStack(spacing: 1) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, result in
                        suggestion(result, selected: highlighted == index)
                    }
                }
                .padding(3)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.13))
                        .allowsHitTesting(false)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("\(accessibilityScope).suggestions")
            }
            if let searchStatus {
                Text(searchStatus).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("\(accessibilityScope).search-status")
            }
        }
        .onAppear { expanded.formUnion(initiallyExpanded) }
        .onChange(of: query) { highlighted = 0 }
        .task(id: search) {
            matches = []
            matchedTerm = nil
            matchedGeneration = nil
            searchStatus = nil
            let term = search.term
            guard term.count >= 2, !Person.isAddress(term) else { return }
            searchStatus = "Microsoft-Verzeichnis wird durchsucht …"
            do {
                try await Task.sleep(for: .milliseconds(300))
                let results = try await model.search(term) { partial in
                    guard !Task.isCancelled, search.generation == model.accountGeneration, search.scope == model.directoryScope else { return }
                    show(partial, for: search)
                }
                guard !Task.isCancelled, search.generation == model.accountGeneration, search.scope == model.directoryScope else { return }
                show(results, for: search)
                if results.matches.isEmpty, results.unavailable.isEmpty {
                    searchStatus = "Keine Treffer. Du kannst eine E-Mail-Adresse eingeben."
                }
            } catch {
                if !Task.isCancelled { searchStatus = Authentication.message(error) }
            }
        }
    }

    private func show(_ results: DirectoryResults, for search: Search) {
        let selected = suggestions.indices.contains(highlighted) ? suggestions[highlighted].id : nil
        matches = results.matches
        matchedTerm = search.term
        matchedGeneration = search.generation
        if let selected, let index = suggestions.firstIndex(where: { $0.id == selected }) { highlighted = index }
        searchStatus = results.warning
        timeBandFixture?.directoryResultIDs = Set(results.matches.map(\.id))
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var inputWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 13)
        let text = query.isEmpty ? "Hinzufügen" : query
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        return min(292, max(75, ceil(width) + 10))
    }

    private var suggestions: [InviteChip] {
        let term = term
        let selected = Set(selection.chips.compactMap { chip -> String? in
            if case .person(let person) = chip { return person.id }
            return nil
        })
        if Person.isAddress(term) {
            let person = Person(name: term, email: term)
            return selected.contains(person.id) ? [] : [.person(person)]
        }
        let groups: [InviteChip] = includePresets && !term.isEmpty ? model.presets
            .filter { preset in preset.name.localizedCaseInsensitiveContains(term) &&
                !selection.chips.contains(where: { $0.id == .preset(preset.id) })
            }.map(InviteChip.preset) : []
        let people = matchedTerm == term && matchedGeneration == model.accountGeneration ? matches.map(\.person).filter { !selected.contains($0.id) }.map(InviteChip.person) : []
        return groups + people
    }

    private func suggestion(_ chip: InviteChip, selected: Bool) -> some View {
        let name: String
        let detail: String
        let people: [Person]
        let id: String
        let sources: String
        switch chip {
        case .person(let person):
            let direct = Person.isAddress(term)
            name = direct ? "E-Mail hinzufügen" : person.name
            detail = person.email
            people = [person]
            id = direct ? "\(accessibilityScope).add-email" : "\(accessibilityScope).result.\(person.id)"
            sources = direct ? "" : matches.first { $0.id == person.id }?.origin ?? ""
        case .preset(let preset):
            name = preset.name
            detail = preset.people.count == 1 ? "1 Person" : "\(preset.people.count) Personen"
            people = preset.people
            id = "\(accessibilityScope).result.preset.\(preset.id)"
            sources = ""
        }
        return Button { add(chip) } label: {
            HStack(spacing: 8) {
                InviteAvatars(people: people)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.callout.weight(.medium))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if !sources.isEmpty {
                    Text(sources).font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.secondary.opacity(0.10), in: Capsule())
                        .accessibilityHidden(true)
                }
                if selected { Text("↩").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true) }
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(Color.accentColor.opacity(selected ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
        .accessibilityValue(sources)
    }

    private func submit() {
        let results = suggestions
        if !results.isEmpty { add(results[min(highlighted, results.count - 1)]) }
    }

    private func moveHighlight(_ delta: Int) -> Bool {
        guard !suggestions.isEmpty else { return false }
        highlighted = max(0, min(suggestions.count - 1, highlighted + delta))
        return true
    }

    private func isExpanded(_ chip: InviteChip) -> Bool {
        if case .preset(let preset) = chip { return expanded.contains(preset.id) }
        return false
    }

    private func toggleExpansion(_ chip: InviteChip) {
        guard case .preset(let preset) = chip else { return }
        if !expanded.insert(preset.id).inserted { expanded.remove(preset.id) }
    }

    private func add(_ chip: InviteChip) {
        selection.add(chip)
        query = ""
        matches = []
        matchedTerm = nil
        searchStatus = nil
    }
}

private struct PeopleSearchField: NSViewRepresentable {
    @Binding var query: String
    @Binding var focused: Bool
    let focusRequest: Int
    let identifier: String
    let label: String
    let submit: () -> Void
    let move: (Int) -> Bool
    let cancel: () -> Void
    let removeLast: () -> Bool

    func makeNSView(context: Context) -> NSTextField {
        let field = TokenTextField(string: query)
        field.didFocus = { context.coordinator.field.focused = true }
        field.placeholderAttributedString = NSAttributedString(
            string: "Hinzufügen", attributes: [.foregroundColor: NSColor.labelColor.withAlphaComponent(0.65)]
        )
        field.font = .systemFont(ofSize: 13)
        field.focusRingType = .none
        field.setAccessibilityLabel(label)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.setAccessibilityIdentifier(identifier)
        field.usesSingleLineMode = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        if context.coordinator.field.focusRequest != focusRequest {
            DispatchQueue.main.async { [weak field] in
                guard let field else { return }
                field.window?.makeFirstResponder(field)
            }
        }
        context.coordinator.field = self
        if let editor = field.currentEditor() {
            if editor.string != query { editor.string = query }
        } else if field.stringValue != query {
            field.stringValue = query
        }
    }

    final class TokenTextField: NSTextField {
        var didFocus: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { DispatchQueue.main.async { [weak self] in self?.didFocus?() } }
            return accepted
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(field: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: PeopleSearchField

        init(field: PeopleSearchField) { self.field = field }

        func controlTextDidChange(_ notification: Notification) {
            guard let textField = notification.object as? NSTextField else { return }
            field.query = textField.currentEditor()?.string ?? textField.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) { field.focused = true }
        func controlTextDidEndEditing(_ notification: Notification) { field.focused = false }

        // AppKit's field editor consumes these commands before SwiftUI receives the keys.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                guard !textView.hasMarkedText() else { return false }
                field.submit()
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                guard field.identifier == "attendees.search", !textView.hasMarkedText(),
                      let window = control.window,
                      let duration = window.contentView?.inputField(identifiedBy: "time.input.duration") else { return false }
                return window.makeFirstResponder(duration)
            case #selector(NSResponder.moveDown(_:)): return field.move(1)
            case #selector(NSResponder.moveUp(_:)): return field.move(-1)
            case #selector(NSResponder.cancelOperation(_:)):
                guard !field.query.isEmpty else { return false }
                field.cancel()
                return true
            case #selector(NSResponder.deleteBackward(_:)):
                return textView.string.isEmpty && field.removeLast()
            default:
                return false
            }
        }
    }
}

private struct InviteChipView: View {
    let chip: InviteChip
    let accessibilityScope: String
    let excluded: [String]
    let expanded: Bool
    let showPersonAvatar: Bool
    let expand: () -> Void
    let remove: () -> Void

    private var name: String {
        switch chip {
        case .person(let person): person.name
        case .preset(let preset): preset.name
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            switch chip {
            case .person(let person):
                if showPersonAvatar { InviteAvatars(people: [person]) }
                Text(person.name).help(person.email)
            case .preset(let preset):
                let active = preset.people.filter { !excluded.contains($0.id) }
                Button(action: expand) {
                    HStack(spacing: 5) {
                        InviteAvatars(people: active)
                        Text(preset.name).fontWeight(.semibold)
                        Text("\(active.count)/\(preset.people.count)").foregroundStyle(.secondary)
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(preset.name), \(active.count) von \(preset.people.count)")
                .accessibilityValue(expanded ? "Ausgeklappt" : "Eingeklappt")
                .accessibilityIdentifier("\(accessibilityScope).expand.\(preset.id)")
            }
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(removalLabel)
            .accessibilityIdentifier("\(accessibilityScope).remove.\(chipKey)")
            .help(removalLabel)
            .fixedSize()
        }
        .modifier(PillSurface(color: fill))
    }

    private var chipKey: String {
        switch chip {
        case .person(let person): "person.\(person.id)"
        case .preset(let preset): "preset.\(preset.id)"
        }
    }

    private var removalLabel: String {
        switch chip {
        case .person: "\(name) entfernen"
        case .preset: "Vorlage \(name) entfernen"
        }
    }

    private var fill: Color {
        switch chip {
        case .person: .secondary
        case .preset: .accentColor
        }
    }
}

private struct PillSurface: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        content.font(.callout).padding(.horizontal, 8).padding(.vertical, 3)
            .frame(minHeight: 26)
            .background(color.opacity(0.13), in: Capsule())
    }
}

struct ChipFlow: Layout {
    private let spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(for: subviews, width: proposal.width ?? .infinity)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(for: subviews, width: proposal.width ?? .infinity)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(for subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        return subviews.map { subview in
            let idealWidth = subview.sizeThatFits(.unspecified).width
            let size = subview.sizeThatFits(ProposedViewSize(width: min(idealWidth, width), height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            return frame
        }
    }
}
