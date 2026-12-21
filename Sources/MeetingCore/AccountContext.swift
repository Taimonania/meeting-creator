import Foundation

public struct MeetingAccount: Hashable, Sendable {
    public let selection: CachedAccountSelection
    public let username: String
    public let organization: String?

    public init(selection: CachedAccountSelection, username: String, organization: String? = nil) {
        self.selection = selection
        self.username = username
        self.organization = organization
    }
    public var directoryName: String {
        organization ?? username.split(separator: "@").last.map(String.init) ?? username
    }

}

public struct AccountToken: Sendable {
    public let account: MeetingAccount
    public let displayName: String?
    public let accessToken: String

    public init(account: MeetingAccount, displayName: String?, accessToken: String) {
        self.account = account
        self.displayName = displayName
        self.accessToken = accessToken
    }
}

public enum AccountPrompt: Equatable {
    case standard, selectAccount, login
    case reauthenticate(MeetingAccount)
}

@MainActor
public protocol AccountTokenCache {
    func allAccounts() throws -> [MeetingAccount]
    func acquireTokenSilent(for account: MeetingAccount, scopes: [String]) async throws -> AccountToken
    func acquireToken(prompt: AccountPrompt) async throws -> AccountToken
    func remove(_ account: MeetingAccount) throws
}

@MainActor
public final class AccountContext {
    private let cache: any AccountTokenCache
    private let defaults: UserDefaults
    private let selectionKey: String
    private var recoveryDisabledKey: String { "\(selectionKey).recoveryDisabled" }
    private var generation = 0

    public init(cache: any AccountTokenCache, defaults: UserDefaults, clientID: UUID, tenantID: UUID?) {
        self.cache = cache
        self.defaults = defaults
        selectionKey = "selectedAccount.\(clientID.uuidString).\(tenantID?.uuidString ?? "organizations")"
    }

    public var selection: CachedAccountSelection? {
        defaults.data(forKey: selectionKey).flatMap { try? JSONDecoder().decode(CachedAccountSelection.self, from: $0) }
    }

    public func resolve(upn: String? = nil) throws -> MeetingAccount {
        let accounts = try cache.allAccounts()
        if let upn {
            let matches = accounts.filter { $0.username.caseInsensitiveCompare(upn) == .orderedSame }
            guard matches.count == 1, let match = matches.first else {
                throw MeetingError.message(matches.isEmpty ? "That Microsoft account is not cached."
                    : "That username matches more than one tenant. Select the account in MeetingCreator and omit the username.")
            }
            return match
        }
        let selected = selection ?? CachedAccountSelection.recover(accounts.map(\.selection),
            disabled: defaults.bool(forKey: recoveryDisabledKey))
        guard let account = accounts.first(where: { $0.selection == selected }) else {
            throw MeetingError.message("Choose a Microsoft 365 work or school account from the MeetingCreator menu.")
        }
        return account
    }

    public func authorize(_ account: MeetingAccount, scopes: [String], remember: Bool = false) async throws -> AccountToken {
        let current = generation
        let token = try await cache.acquireTokenSilent(for: account, scopes: scopes)
        guard token.account.selection == account.selection, !token.accessToken.isEmpty else {
            throw MeetingError.message("Microsoft returned an unexpected account or tenant.")
        }
        try checkGeneration(current)
        if remember { try save(account.selection) }
        return token
    }

    public func add(prompt: AccountPrompt, remember: Bool = true) async throws -> AccountToken {
        let current = generation
        let token = try await cache.acquireToken(prompt: prompt)
        guard !token.accessToken.isEmpty else {
            throw MeetingError.message("Microsoft did not return an access token.")
        }
        if case .reauthenticate(let account) = prompt, token.account.selection != account.selection {
            throw MeetingError.message("Wähle bei der erneuten Anmeldung das Konto \(account.username).")
        }
        try checkGeneration(current)
        if remember { try save(token.account.selection) }
        return token
    }

    public func remove(_ account: MeetingAccount) throws {
        let wasSelected = (selection ?? (try? resolve().selection))?.accountID == account.selection.accountID
        try cache.remove(account)
        generation += 1
        if wasSelected {
            defaults.removeObject(forKey: selectionKey)
            defaults.set(true, forKey: recoveryDisabledKey)
        }
    }

    private func checkGeneration(_ current: Int) throws {
        guard current == generation else { throw MeetingError.message("The Microsoft account changed. Try again.") }
    }

    private func save(_ selected: CachedAccountSelection) throws {
        defaults.set(try JSONEncoder().encode(selected), forKey: selectionKey)
        defaults.removeObject(forKey: recoveryDisabledKey)
        generation += 1
    }
}
