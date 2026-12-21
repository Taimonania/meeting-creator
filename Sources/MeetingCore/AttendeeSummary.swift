import Foundation

package struct AttendeeSummary {
    private let labels: [String]
    private let remainingPeople: [Int]
    package let fullText: String

    package init(_ selection: PeopleSelection) {
        let people = selection.people
        var labels: [String] = []
        var represented = Set<String>()
        var remainingPeople = [people.count]

        for chip in selection.chips {
            guard case .preset(let preset) = chip else { continue }
            let members = Set(preset.people.filter { !selection.isExcluded($0) }.map(\.id))
            guard !members.isEmpty else { continue }
            labels.append("\(preset.name) (\(members.count))")
            represented.formUnion(members)
            remainingPeople.append(people.count - represented.count)
        }
        for person in people where represented.insert(person.id).inserted {
            labels.append(Self.shortName(person))
            remainingPeople.append(people.count - represented.count)
        }
        self.labels = labels
        self.remainingPeople = remainingPeople
        fullText = labels.joined(separator: ", ")
    }

    package func fitting(_ fits: (String) -> Bool) -> String {
        if fits(fullText) { return fullText }
        var best = "+\(remainingPeople[0])"
        var prefix = ""
        for (index, label) in labels.enumerated() {
            prefix += prefix.isEmpty ? label : ", \(label)"
            guard fits(prefix) else { break }
            let remaining = remainingPeople[index + 1]
            let text = remaining == 0 ? prefix : "\(prefix), +\(remaining)"
            if fits(text) { best = text }
        }
        return best
    }

    private static func shortName(_ person: Person) -> String {
        let name = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || Person.isAddress(name) {
            let address = name.isEmpty ? person.email : name
            return String(address.prefix(while: { $0 != "@" }))
        }
        let parts = name.split(whereSeparator: \.isWhitespace)
        guard parts.count > 1, let initial = parts.last?.first(where: \.isLetter) else { return name }
        return "\(parts[0])\u{00A0}\(initial.uppercased())"
    }
}
