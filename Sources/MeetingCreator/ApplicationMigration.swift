import AppKit
import MeetingCore

@MainActor
enum ApplicationMigration {
    static let legacyIdentifier = "com.taimonania.meetingbar"
    static let legacyAppName = "Meeting Bar.app"
    private static let preferencesMarker = "MigratedMeetingBarPreferences"
    private static let preferenceKeys = [
        "RecordNewMeetings", "SentenceRecognitionOptions",
        "SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SUSendProfile",
    ]

    static func prepare() throws {
        guard Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier else { return }
        try LocalStore.migrateLegacyData()
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: preferencesMarker) else { return }
        if let legacy = defaults.persistentDomain(forName: legacyIdentifier) {
            for key in preferenceKeys where defaults.object(forKey: key) == nil {
                if let value = legacy[key] { defaults.set(value, forKey: key) }
            }
        }
        defaults.set(true, forKey: preferencesMarker)
    }

    static func renameBundleIfNeeded(resume: @escaping @MainActor () -> Void) -> Bool {
        let old = Bundle.main.bundleURL
        guard Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier,
              old.lastPathComponent == legacyAppName else { return false }
        let destination = old.deletingLastPathComponent().appending(path: "MeetingCreator.app", directoryHint: .isDirectory)
        do {
            let properties = try old.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard properties.isDirectory == true, properties.isSymbolicLink != true else { return false }
            // Sparkle has installed this signed bundle at the old name. Only move our own bundle.
            try FileManager.default.moveItem(at: old, to: destination)
        } catch {
            NSLog("Could not finish the MeetingCreator filename migration: %@", error.localizedDescription)
            return false
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: destination, configuration: configuration) { app, error in
            Task { @MainActor in
                if app != nil { NSApp.terminate(nil); return }
                NSLog("Could not relaunch MeetingCreator: %@", error?.localizedDescription ?? "Unknown error")
                do { try FileManager.default.moveItem(at: destination, to: old) }
                catch { NSLog("Could not restore the previous app path: %@", error.localizedDescription) }
                resume()
            }
        }
        return true
    }
}
