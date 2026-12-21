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

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            group("Schnelle Analyse · Jev", image: "bolt") {
                ProviderStatus(access: model.jevAccess, connection: model.jevConnection,
                               statusID: "recognition.jev.saved", checkID: "recognition.jev.check",
                               canCheck: model.jevKeySuffix != nil, check: checkJev) {
                    if model.jevKeySuffix != nil {
                        Button("Ändern") {
                            jevError = nil
                            editingKey = true
                            keyFocused = true
                        }
                        .disabled(editingKey || model.jevConnection == .checking)
                        Button("Entfernen", action: removeKey)
                            .disabled(model.jevConnection == .checking)
                    }
                }
                Toggle("Schnelle Analyse erlauben", isOn: $model.recognitionOptions.jevEnabled)
                    .toggleStyle(.switch).controlSize(.small)
                    .accessibilityIdentifier("recognition.jev.enabled")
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
                if let jevError {
                    Label(jevError, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
            }
            group("Ausführliche Analyse · Claude Code", image: "magnifyingglass") {
                ProviderStatus(access: model.claudeAccess, connection: model.claudeConnection,
                               statusID: "recognition.claude.status", checkID: "recognition.claude.check",
                               canCheck: true, check: { Task { await model.checkClaudeConnection() } }) {
                    EmptyView()
                }
                Text("Modell · Haiku").foregroundStyle(.secondary)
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

private struct ProviderStatus<Actions: View>: View {
    let access: MenuModel.ProviderAccess
    let connection: MenuModel.ProviderConnection?
    let statusID: String
    let checkID: String
    let canCheck: Bool
    let check: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                switch access {
                case .ready(let message): status(message, success: true)
                case .warning(let message): status(message, success: false)
                case .checking: checking("Anmeldung wird geprüft …")
                }
            }
            .accessibilityIdentifier(statusID)

            switch connection {
            case .checking:
                checking("Prüfe …")
            case .connected(let time):
                status("Verbunden · \(time.formatted(AppIdentity.timestampStyle))", success: true)
            case .failed(let reason):
                status(reason, success: false)
            case nil:
                EmptyView()
            }

            HStack {
                actions()
                Spacer()
                Button("Verbindung prüfen", action: check)
                    .disabled(!canCheck || connection == .checking)
                    .accessibilityIdentifier(checkID)
            }
        }
    }

    private func checking(_ message: String) -> some View {
        HStack(spacing: 5) {
            ProgressView().controlSize(.small)
            Text(message).foregroundStyle(.secondary)
        }
    }

    private func status(_ message: String, success: Bool) -> some View {
        Label(message, systemImage: success ? "checkmark.circle" : "exclamationmark.circle")
            .foregroundStyle(success ? Color.green : .orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}
