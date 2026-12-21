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

    private static func keyQuery(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: AppIdentity.bundleIdentifier + ".recognition",
         kSecAttrAccount as String: account, kSecUseDataProtectionKeychain as String: true]
    }

    static func readKey(account: String = "Jev") throws -> String? {
        var query = keyQuery(account: account)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw MeetingError.message("Der gespeicherte Jev-Schlüssel ist nicht lesbar.")
        }
        return key
    }

    static func saveKey(_ key: String, account: String = "Jev") throws {
        let keyQuery = keyQuery(account: account)
        let data = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(keyQuery as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            var item = keyQuery.merging(data) { _, value in value }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            try check(SecItemAdd(item as CFDictionary, nil))
        } else { try check(status) }
    }

    static func deleteKey(account: String = "Jev") throws {
        let status = SecItemDelete(keyQuery(account: account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
            throw MeetingError.message("Jev-Schlüsselbund: \(detail)")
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
    @State private var jevError: String?
    @State private var editingKey = false
    @FocusState private var keyFocused: Bool
    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    @State private var checking = false
    @State private var connection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            group("Schnelle Analyse · Jev", image: "bolt") {
                Toggle("Schnelle Analyse erlauben", isOn: $model.recognitionOptions.jevEnabled)
                    .toggleStyle(.switch).controlSize(.small)
                    .accessibilityIdentifier("recognition.jev.enabled")
                if let suffix = model.jevKeySuffix {
                    Label("Schlüssel gespeichert · …\(suffix)", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("recognition.jev.saved")
                    HStack {
                        Button("Ändern") {
                            jevError = nil
                            editingKey = true
                            keyFocused = true
                        }
                        .disabled(editingKey || model.jevConnection == .checking)
                        Button("Entfernen", action: removeKey)
                            .disabled(model.jevConnection == .checking)
                        Spacer()
                        Button("Verbindung prüfen", action: checkJev)
                            .disabled(model.jevConnection == .checking)
                            .accessibilityIdentifier("recognition.jev.check")
                    }
                }
                if model.jevKeySuffix == nil || editingKey {
                    SecureField(editingKey ? "Neuen Jev-Schlüssel eingeben" : "Jev-Schlüssel", text: $key)
                        .textFieldStyle(.roundedBorder)
                        .focused($keyFocused)
                        .onSubmit(saveKey)
                        .accessibilityIdentifier("recognition.jev.key")
                    HStack {
                        if editingKey { Button("Abbrechen", action: closeKeyEditor) }
                        Spacer()
                        Button("Speichern", action: saveKey)
                            .disabled(trimmedKey.isEmpty || model.jevConnection == .checking)
                    }
                }
                switch model.jevConnection {
                case .checking:
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text("Verbindung wird geprüft …").foregroundStyle(.secondary)
                    }
                case .connected(let time):
                    Label("Verbunden · \(time.formatted(date: .abbreviated, time: .shortened))", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                        .help("Prüft den Zugriff auf den Modellkatalog. Der Katalog zeigt keinen Kontostand an.")
                case .failed(let reason):
                    Label(reason, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                case nil: EmptyView()
                }
                if let error = jevError ?? model.jevKeyReadError {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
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

    private func saveKey() {
        guard !trimmedKey.isEmpty, model.jevConnection != .checking else { return }
        do {
            try model.saveJevKey(trimmedKey)
            closeKeyEditor()
            checkJev()
        } catch { jevError = error.localizedDescription }
    }

    private func removeKey() {
        do {
            try model.removeJevKey()
            closeKeyEditor()
        } catch { jevError = error.localizedDescription }
    }

    private func closeKeyEditor() {
        key = ""
        editingKey = false
        keyFocused = false
        jevError = nil
    }

    private func checkJev() {
        jevError = nil
        Task { await model.checkJevConnection() }
    }
}
