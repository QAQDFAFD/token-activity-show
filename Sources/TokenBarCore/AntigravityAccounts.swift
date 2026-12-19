import Foundation

public struct AntigravityAccount: Identifiable, Hashable, Sendable {
    public let id: String
    public let email: String

    public init(id: String, email: String) {
        self.id = id
        self.email = email
    }
}

public struct AntigravityAccountsSnapshot: Sendable, Equatable {
    public let accounts: [AntigravityAccount]
    public let currentID: String?

    public init(accounts: [AntigravityAccount], currentID: String?) {
        self.accounts = accounts
        self.currentID = currentID
    }

    public var current: AntigravityAccount? {
        guard let currentID = self.currentID else { return nil }
        return self.accounts.first { $0.id == currentID }
    }
}

public struct AntigravityAccountsState: Sendable, Equatable {
    public var accounts: [AntigravityAccount]
    public var currentID: String?
    public var isSwitching: Bool
    public var isAdding: Bool
    public var error: String?

    public init(
        accounts: [AntigravityAccount] = [],
        currentID: String? = nil,
        isSwitching: Bool = false,
        isAdding: Bool = false,
        error: String? = nil)
    {
        self.accounts = accounts
        self.currentID = currentID
        self.isSwitching = isSwitching
        self.isAdding = isAdding
        self.error = error
    }

    public static let empty = AntigravityAccountsState()

    public var current: AntigravityAccount? {
        guard let currentID = self.currentID else { return nil }
        return self.accounts.first { $0.id == currentID }
    }

    public var isBusy: Bool {
        self.isSwitching || self.isAdding
    }
}

public enum AntigravityAccountError: Error, LocalizedError, Equatable, Sendable {
    case cliMissing
    case cliLaunchFailed
    case profileNotFound
    case invalidCredential
    case storage(String)
    case keychain(String)
    case loginFailed(Int32)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .cliMissing:
            return "未找到 agy CLI"
        case .cliLaunchFailed:
            return "无法启动 agy login"
        case .profileNotFound:
            return "未找到该 Antigravity 账号"
        case .invalidCredential:
            return "Antigravity 凭据无效，无法切换"
        case let .storage(message):
            return message
        case let .keychain(message):
            return message
        case let .loginFailed(code):
            return "agy 登录失败（退出码 \(code)）"
        case .cancelled:
            return "已取消登录"
        }
    }
}

protocol AntigravityKeychainClient: Sendable {
    func readSecret() throws -> String?
    func writeSecret(_ secret: String) throws
    func deleteSecret() throws
}

struct SystemAntigravityKeychain: AntigravityKeychainClient {
    private static let securityURL = URL(fileURLWithPath: "/usr/bin/security")
    private static let service = "gemini"
    private static let account = "antigravity"

    func readSecret() throws -> String? {
        let result = try Self.run(
            arguments: ["find-generic-password", "-s", Self.service, "-a", Self.account, "-w"],
            input: nil)
        guard result.status == 0 else {
            let error = String(decoding: result.stderr, as: UTF8.self).lowercased()
            if result.status == 44
                || error.contains("could not be found")
                || error.contains("specified item could not be found")
            {
                return nil
            }
            throw AntigravityAccountError.keychain("无法读取 macOS 钥匙串中的 agy 凭据")
        }
        let secret = String(decoding: result.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return secret.isEmpty ? nil : secret
    }

    func writeSecret(_ secret: String) throws {
        let command = "add-generic-password -U -s \(Self.service) -a \(Self.account) -w \(secret)\n"
        let result = try Self.run(arguments: ["-i"], input: Data(command.utf8))
        guard result.status == 0 else {
            throw AntigravityAccountError.keychain("无法写入 macOS 钥匙串中的 agy 凭据")
        }
    }

    func deleteSecret() throws {
        let result = try Self.run(
            arguments: ["delete-generic-password", "-s", Self.service, "-a", Self.account],
            input: nil)
        guard result.status == 0 || result.status == 44 else {
            throw AntigravityAccountError.keychain("无法删除 macOS 钥匙串中的 agy 凭据")
        }
    }

    private struct ProcessResult {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private static func run(arguments: [String], input: Data?) throws -> ProcessResult {
        let process = Process()
        process.executableURL = Self.securityURL
        process.arguments = arguments

        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error

        var inputPipe: Pipe?
        if let input {
            let pipe = Pipe()
            process.standardInput = pipe
            inputPipe = pipe
            _ = input
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        do {
            try process.run()
        } catch {
            throw AntigravityAccountError.keychain("无法访问 macOS 钥匙串")
        }

        if let input, let pipe = inputPipe {
            _ = try? pipe.fileHandleForWriting.write(contentsOf: input)
            try? pipe.fileHandleForWriting.close()
        }

        let deadline = Date().addingTimeInterval(15)
        while process.isRunning, Date() < deadline {
            usleep(20_000)
        }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            throw AntigravityAccountError.keychain("访问 macOS 钥匙串超时")
        }
        process.waitUntilExit()

        let stdout = output.fileHandleForReading.readDataToEndOfFile()
        let stderr = error.fileHandleForReading.readDataToEndOfFile()
        return ProcessResult(status: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}

enum AntigravityTokenCodec {
    static let keychainPrefix = "go-keyring-base64:"

    static func decodeSecret(_ secret: String) -> [String: Any]? {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload = trimmed
        if trimmed.hasPrefix(self.keychainPrefix) {
            let encoded = String(trimmed.dropFirst(self.keychainPrefix.count))
            guard let data = Data(base64Encoded: encoded),
                  let decoded = String(data: data, encoding: .utf8)
            else {
                return nil
            }
            payload = decoded
        }
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let raw = object as? [String: Any]
        else {
            return nil
        }
        return self.normalize(raw)
    }

    static func encodeSecret(_ token: [String: Any], preserving base: [String: Any]?) -> String? {
        var merged = base ?? [:]
        merged.removeValue(forKey: "id_token")
        merged.removeValue(forKey: "id_token_email")
        for (key, value) in token {
            merged[key] = value
        }
        guard JSONSerialization.isValidJSONObject(merged),
              let data = try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys])
        else {
            return nil
        }
        return self.keychainPrefix + data.base64EncodedString()
    }

    static func normalize(_ raw: [String: Any]) -> [String: Any]? {
        if self.isValid(raw) { return raw }

        guard let refresh = JSONValue.string(raw["refresh_token"]) else { return nil }
        var token: [String: Any] = [
            "access_token": JSONValue.string(raw["access_token"]) ?? "",
            "token_type": JSONValue.string(raw["token_type"]) ?? "Bearer",
            "refresh_token": refresh,
        ]
        if let expiryMilliseconds = JSONValue.double(raw["expiry_date"]), expiryMilliseconds > 0 {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            token["expiry"] = formatter.string(
                from: Date(timeIntervalSince1970: expiryMilliseconds / 1000))
        }

        var nested: [String: Any] = [
            "token": token,
            "auth_method": JSONValue.string(raw["auth_method"]) ?? "oauth",
        ]
        if let idToken = JSONValue.string(raw["id_token"]) {
            nested["id_token"] = idToken
        }
        if let email = JSONValue.string(raw["id_token_email"]) {
            nested["id_token_email"] = email
        }
        return nested
    }

    static func isValid(_ token: [String: Any]) -> Bool {
        guard let nested = token["token"] as? [String: Any] else { return false }
        return JSONValue.string(nested["refresh_token"]) != nil
    }

    static func refreshToken(_ token: [String: Any]) -> String? {
        guard let nested = token["token"] as? [String: Any] else { return nil }
        return JSONValue.string(nested["refresh_token"])
    }

    static func identityEmail(_ token: [String: Any]) -> String? {
        if let idToken = JSONValue.string(token["id_token"]),
           let email = JWT.string(idToken, "email")
        {
            return email
        }
        return JSONValue.string(token["id_token_email"])
    }

    static func fileData(_ token: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(token) else { return nil }
        return try? JSONSerialization.data(
            withJSONObject: token,
            options: [.prettyPrinted, .sortedKeys])
    }

    static func jsonData(_ token: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(token) else { return nil }
        return try? JSONSerialization.data(withJSONObject: token, options: [.sortedKeys])
    }
}

public struct AntigravityAccountManager: Sendable {
    private enum Mode: Sendable {
        case file
        case keychain(any AntigravityKeychainClient)
    }

    private struct StoredAccount {
        var id: String
        var email: String
        var token: [String: Any]
        var addedAt: Date
        var updatedAt: Date
    }

    private struct StoredFile {
        var currentID: String?
        var accounts: [StoredAccount] = []
    }

    private enum SecureFile {
        static func write(_ data: Data, to url: URL) throws {
            let fileManager = FileManager.default
            let directory = url.deletingLastPathComponent()
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try? fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path)

            let temporary = directory.appendingPathComponent(
                ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
            do {
                try data.write(to: temporary, options: [])
                try fileManager.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: temporary.path)
                if fileManager.fileExists(atPath: url.path) {
                    _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
                } else {
                    try fileManager.moveItem(at: temporary, to: url)
                }
                try? fileManager.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: url.path)
            } catch {
                try? fileManager.removeItem(at: temporary)
                throw error
            }
        }
    }

    private static let ioLock = NSLock()

    private let paths: Paths
    private let mode: Mode

    public init(paths: Paths = Paths()) {
        self.paths = paths
        if paths.antigravityUsesSystemKeychain {
            self.mode = .keychain(SystemAntigravityKeychain())
        } else {
            self.mode = .file
        }
    }

    init(paths: Paths, keychainClient: any AntigravityKeychainClient) {
        self.paths = paths
        self.mode = .keychain(keychainClient)
    }

    public func storedSnapshot() throws -> AntigravityAccountsSnapshot {
        try Self.withLock {
            self.snapshot(from: try self.loadFile())
        }
    }

    public func syncLiveAccount() throws -> AntigravityAccountsSnapshot {
        try Self.withLock {
            var file = try self.loadFile()
            let changed = try self.syncLive(into: &file)
            if changed {
                try self.saveFile(file)
            }
            return self.snapshot(from: file)
        }
    }

    public func switchAccount(to id: String) throws -> AntigravityAccountsSnapshot {
        try Self.withLock {
            var file = try self.loadFile()
            let liveChanged = try self.syncLive(into: &file)
            guard let index = file.accounts.firstIndex(where: { $0.id == id }) else {
                if liveChanged {
                    try self.saveFile(file)
                }
                throw AntigravityAccountError.profileNotFound
            }

            let token = file.accounts[index].token
            try self.writeLiveToken(token)
            file.currentID = id
            file.accounts[index].updatedAt = Date()
            try self.saveFile(file)
            return self.snapshot(from: file)
        }
    }

    /// Runs the official `agy login` flow while keeping the current login saved.
    /// A failed or cancelled login restores the previous live credential if `agy` touched it.
    public func addAccount() async throws -> AntigravityAccountsSnapshot {
        guard let cli = self.paths.antigravityCLI else {
            throw AntigravityAccountError.cliMissing
        }

        let originalLive: [String: Any]? = try Self.withLock {
            var file = try self.loadFile()
            if try self.syncLive(into: &file) {
                try self.saveFile(file)
            }
            return try self.readLiveToken()
        }

        let process = Process()
        process.executableURL = cli
        process.arguments = ["login"]
        var environment = ProcessInfo.processInfo.environment
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        for (key, value) in self.paths.antigravityStorageEnvironment {
            environment[key] = value
        }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw AntigravityAccountError.cliLaunchFailed
        }

        do {
            try await Self.waitForLogin(process)
        } catch {
            try self.restoreLiveAfterFailedLogin(original: originalLive)
            throw AntigravityAccountError.cancelled
        }

        let status = process.terminationStatus
        guard status == 0 else {
            try self.restoreLiveAfterFailedLogin(original: originalLive)
            throw AntigravityAccountError.loginFailed(status)
        }
        return try self.syncLiveAccount()
    }

    private static func withLock<T>(_ body: () throws -> T) rethrows -> T {
        Self.ioLock.lock()
        defer { Self.ioLock.unlock() }
        return try body()
    }

    private static func waitForLogin(_ process: Process) async throws {
        do {
            while process.isRunning {
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        } catch {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            throw error
        }
    }

    private func restoreLiveAfterFailedLogin(original: [String: Any]?) throws {
        try Self.withLock {
            if let original {
                let current = try? self.readLiveToken()
                let currentRefresh = current.flatMap { AntigravityTokenCodec.refreshToken($0) }
                let originalRefresh = AntigravityTokenCodec.refreshToken(original)
                if currentRefresh != originalRefresh {
                    try self.writeLiveToken(original)
                }
            } else if (try? self.readLiveToken()) != nil {
                try self.removeLiveToken()
            }
            var file = try self.loadFile()
            if try self.syncLive(into: &file) {
                try self.saveFile(file)
            }
        }
    }

    @discardableResult
    private func syncLive(into file: inout StoredFile) throws -> Bool {
        guard let live = try self.readLiveToken() else {
            if file.currentID != nil {
                file.currentID = nil
                return true
            }
            return false
        }

        let now = Date()
        let email = AntigravityTokenCodec.identityEmail(live)
        let refresh = AntigravityTokenCodec.refreshToken(live)
        var matchIndex: Int?
        if let refresh {
            matchIndex = file.accounts.firstIndex {
                AntigravityTokenCodec.refreshToken($0.token) == refresh
            }
        }
        if matchIndex == nil, let email {
            matchIndex = file.accounts.firstIndex {
                $0.email.caseInsensitiveCompare(email) == .orderedSame
            }
        }

        if let index = matchIndex {
            var account = file.accounts[index]
            var changed = false
            let resolvedEmail = email ?? account.email
            if account.email != resolvedEmail {
                account.email = resolvedEmail
                changed = true
            }
            if AntigravityTokenCodec.jsonData(account.token)
                != AntigravityTokenCodec.jsonData(live)
            {
                account.token = live
                account.updatedAt = now
                changed = true
            }
            if file.currentID != account.id {
                file.currentID = account.id
                changed = true
            }
            if changed {
                file.accounts[index] = account
            }
            return changed
        }

        let resolvedEmail = email ?? "Google 账号"
        let baseID = (email ?? UUID().uuidString).lowercased()
        var id = baseID
        var suffix = 2
        while file.accounts.contains(where: { $0.id == id }) {
            id = "\(baseID)-\(suffix)"
            suffix += 1
        }
        file.accounts.append(StoredAccount(
            id: id,
            email: resolvedEmail,
            token: live,
            addedAt: now,
            updatedAt: now))
        file.currentID = id
        return true
    }

    private func snapshot(from file: StoredFile) -> AntigravityAccountsSnapshot {
        let accounts = file.accounts.map {
            AntigravityAccount(id: $0.id, email: $0.email)
        }
        let currentID = file.currentID.flatMap { id in
            accounts.contains { $0.id == id } ? id : nil
        }
        return AntigravityAccountsSnapshot(accounts: accounts, currentID: currentID)
    }

    private func loadFile() throws -> StoredFile {
        let url = self.paths.antigravityAccountsFile
        guard FileManager.default.fileExists(atPath: url.path) else {
            return StoredFile()
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw AntigravityAccountError.storage("无法读取 Antigravity 账号文件")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any]
        else {
            throw AntigravityAccountError.storage("Antigravity 账号文件格式无法解析")
        }

        let currentID = JSONValue.string(root["currentID"])
        var accounts: [StoredAccount] = []
        for case let item as [String: Any] in (root["accounts"] as? [Any] ?? []) {
            guard let id = JSONValue.string(item["id"]),
                  let email = JSONValue.string(item["email"]),
                  let token = item["token"] as? [String: Any],
                  AntigravityTokenCodec.isValid(token)
            else {
                continue
            }
            let addedAt = JSONValue.double(item["addedAt"])
                .map { Date(timeIntervalSince1970: $0) } ?? Date()
            let updatedAt = JSONValue.double(item["updatedAt"])
                .map { Date(timeIntervalSince1970: $0) } ?? addedAt
            accounts.append(StoredAccount(
                id: id,
                email: email,
                token: token,
                addedAt: addedAt,
                updatedAt: updatedAt))
        }
        return StoredFile(currentID: currentID, accounts: accounts)
    }

    private func saveFile(_ file: StoredFile) throws {
        let root: [String: Any] = [
            "version": 1,
            "currentID": file.currentID ?? NSNull(),
            "accounts": file.accounts.map { account -> [String: Any] in
                [
                    "id": account.id,
                    "email": account.email,
                    "token": account.token,
                    "addedAt": account.addedAt.timeIntervalSince1970,
                    "updatedAt": account.updatedAt.timeIntervalSince1970,
                ]
            },
        ]
        guard JSONSerialization.isValidJSONObject(root),
              let data = try? JSONSerialization.data(
                  withJSONObject: root,
                  options: [.prettyPrinted, .sortedKeys])
        else {
            throw AntigravityAccountError.storage("Antigravity 账号文件编码失败")
        }
        do {
            try SecureFile.write(data, to: self.paths.antigravityAccountsFile)
        } catch {
            throw AntigravityAccountError.storage("无法写入 Antigravity 账号文件")
        }
    }

    private func readLiveToken() throws -> [String: Any]? {
        switch self.mode {
        case .file:
            return try self.readTokenFile()
        case let .keychain(client):
            var keychainError: Error?
            do {
                if let secret = try client.readSecret(),
                   let token = AntigravityTokenCodec.decodeSecret(secret),
                   AntigravityTokenCodec.isValid(token)
                {
                    return token
                }
            } catch {
                keychainError = error
            }
            if let token = try self.readTokenFile() {
                return token
            }
            if let keychainError {
                throw keychainError
            }
            return nil
        }
    }

    private func readTokenFile() throws -> [String: Any]? {
        for url in [self.paths.antigravityTokenFile, self.paths.antigravityLegacyTokenFile] {
            guard let data = try? Data(contentsOf: url) else { continue }
            guard let object = try? JSONSerialization.jsonObject(with: data),
                  let raw = object as? [String: Any],
                  let token = AntigravityTokenCodec.normalize(raw),
                  AntigravityTokenCodec.isValid(token)
            else {
                continue
            }
            return token
        }
        return nil
    }

    private func writeLiveToken(_ token: [String: Any]) throws {
        guard AntigravityTokenCodec.isValid(token) else {
            throw AntigravityAccountError.invalidCredential
        }
        switch self.mode {
        case .file:
            guard let data = AntigravityTokenCodec.fileData(token) else {
                throw AntigravityAccountError.invalidCredential
            }
            do {
                try SecureFile.write(data, to: self.paths.antigravityTokenFile)
            } catch {
                throw AntigravityAccountError.storage("无法写入 agy token 文件")
            }
        case let .keychain(client):
            let existing = try client.readSecret().flatMap {
                AntigravityTokenCodec.decodeSecret($0)
            }
            guard let encoded = AntigravityTokenCodec.encodeSecret(token, preserving: existing) else {
                throw AntigravityAccountError.invalidCredential
            }
            try client.writeSecret(encoded)
            guard let secret = try client.readSecret(),
                  let written = AntigravityTokenCodec.decodeSecret(secret),
                  AntigravityTokenCodec.refreshToken(written)
                    == AntigravityTokenCodec.refreshToken(token)
            else {
                throw AntigravityAccountError.keychain("写入 macOS 钥匙串后校验失败")
            }
            let mirror = self.paths.antigravityTokenFile
            if self.paths.fileExists(mirror),
               let data = AntigravityTokenCodec.fileData(token)
            {
                try SecureFile.write(data, to: mirror)
            }
        }
    }

    private func removeLiveToken() throws {
        switch self.mode {
        case .file:
            break
        case let .keychain(client):
            do {
                try client.deleteSecret()
            } catch {
                throw AntigravityAccountError.keychain("无法清理 macOS 钥匙串中的 agy 凭据")
            }
        }
        let fileManager = FileManager.default
        for url in [self.paths.antigravityTokenFile, self.paths.antigravityLegacyTokenFile] {
            guard fileManager.fileExists(atPath: url.path) else { continue }
            do {
                try fileManager.removeItem(at: url)
            } catch {
                throw AntigravityAccountError.storage("无法清理 agy token 文件")
            }
        }
    }
}
