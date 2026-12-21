import MeetingCore
import Security
import SwiftUI

struct RecognitionOptions: Codable, Equatable {
    var jevEnabled = true
    var appleEnabled = true

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        jevEnabled = try values.decodeIfPresent(Bool.self, forKey: .jevEnabled) ?? true
        appleEnabled = try values.decodeIfPresent(Bool.self, forKey: .appleEnabled) ?? true
    }
}

@MainActor
enum RecognitionPreferences {
    private static let key = "SentenceRecognitionOptions"

    static var options: RecognitionOptions {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return .init() }
            return (try? JSONDecoder().decode(RecognitionOptions.self, from: data)) ?? .init()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    private static var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: AppIdentity.bundleIdentifier + ".recognition",
         kSecAttrAccount as String: "Jev", kSecUseDataProtectionKeychain as String: true]
    }

    static func readKey() throws -> String? {
        var query = keyQuery
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func saveKey(_ key: String) throws {
        let data = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(keyQuery as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            var item = keyQuery.merging(data) { _, value in value }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            try check(SecItemAdd(item as CFDictionary, nil))
        } else { try check(status) }
    }

    static func deleteKey() throws {
        let status = SecItemDelete(keyQuery as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw MeetingError.message("Der Jev-Schlüssel konnte nicht im Schlüsselbund geändert werden (\(status)).")
        }
    }

    static func analyze(_ sentence: String, context: MeetingSentence, catalog: RecognitionCatalog) async throws -> RecognizedMeeting {
        if Authentication.usesAccountFixture {
            return try RecognitionFixture.analyze(sentence, context: context, catalog: catalog)
        }
        if let executable = await SentenceRecognition.findClaude(),
           await SentenceRecognition.login(executable)?.usesSubscription == true {
            let analyzer = WarmClaude(executable: executable)
            defer { analyzer.shutdown() }
            return try await analyzer.analyze(sentence, context: context, catalog: catalog)
        }
        if options.appleEnabled, OnDeviceSentence.isAvailable {
            return try await OnDeviceSentence.analyze(sentence, context: context, catalog: catalog)
        }
        throw MeetingError.message("Claude Code ist nicht bereit. Verwende die strukturierten Meetingfelder.")
    }
}

struct RecognitionSettings: View {
    @Bindable var model: MenuModel
    @State private var key = ""
    @State private var error: String?
    @State private var checking = false
    @State private var connection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            group("Schnelle Analyse · Jev", image: "bolt") {
                Toggle("Schnelle Analyse erlauben", isOn: $model.recognitionOptions.jevEnabled)
                    .toggleStyle(.switch).controlSize(.small)
                    .accessibilityIdentifier("recognition.jev.enabled")
                SecureField(model.hasJevKey ? "Neuen Jev-Schlüssel eingeben" : "Jev-Schlüssel", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("recognition.jev.key")
                HStack {
                    Button("Speichern") { update { try RecognitionPreferences.saveKey(key.trimmingCharacters(in: .whitespacesAndNewlines)) } }
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if model.hasJevKey {
                        Button("Entfernen") { update { try RecognitionPreferences.deleteKey() } }
                    }
                }
                Text("Der Schlüssel wird im Schlüsselbund gespeichert.")
                    .foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(.orange) }
            }
            group("Ausführliche Analyse · Claude Code", image: "magnifyingglass") {
                Text(model.claudeStatus)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("recognition.claude.status")
                HStack {
                    Text("Modell · Haiku").foregroundStyle(.secondary)
                    Spacer()
                    Button("Verbindung prüfen") {
                        checking = true
                        Task {
                            await model.discoverRecognition()
                            if let claude = model.warmClaude {
                                do {
                                    _ = try await claude.analyze("Demo morgen um 13:15", context: MeetingSentence(),
                                                                 catalog: RecognitionCatalog(presets: []))
                                    connection = "Verbindung bereit."
                                } catch { connection = "Claude Code konnte den Testsatz nicht auswerten." }
                            } else { connection = model.claudeStatus }
                            checking = false
                        }
                    }
                    .disabled(checking)
                    .accessibilityIdentifier("recognition.claude.check")
                }
                if let connection { Text(connection).foregroundStyle(.secondary) }
            }
            group("Apple Intelligence (Notlösung, ungenau)", image: "exclamationmark.triangle") {
                Text("Nur wenn Claude Code nicht verfügbar ist.")
                    .foregroundStyle(.secondary)
                Toggle("Notlösung erlauben", isOn: $model.recognitionOptions.appleEnabled)
                    .toggleStyle(.switch).controlSize(.small)
                    .accessibilityIdentifier("recognition.apple.enabled")
            }
        }
        .accessibilityIdentifier("recognition.settings")
    }

    private func group<Content: View>(_ title: String, image: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: image).font(.system(size: 12, weight: .semibold))
            content().font(.system(size: 11))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }

    private func update(_ save: () throws -> Void) {
        do {
            try save()
            try model.refreshJevKey()
            key = ""
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
