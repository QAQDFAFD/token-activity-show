import XCTest
@testable import TokenBarCore

final class FakeAntigravityKeychain: AntigravityKeychainClient, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String] = [:]
    private var writeError: Error?
    private var readErrors: [String: Error] = [:]

    init(secret: String? = nil, account: String = "antigravity") {
        if let secret {
            self.secrets[account] = secret
        }
    }

    func readSecret(account: String) throws -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        if let error = self.readErrors[account] {
            throw error
        }
        return self.secrets[account]
    }

    func writeSecret(_ secret: String, account: String) throws {
        self.lock.lock()
        defer { self.lock.unlock() }
        if let writeError {
            throw writeError
        }
        self.secrets[account] = secret
    }

    func deleteSecret(account: String) throws {
        self.lock.lock()
        defer { self.lock.unlock() }
        if let writeError {
            throw writeError
        }
        self.secrets.removeValue(forKey: account)
    }

    func replaceSecret(_ secret: String?, account: String = "antigravity") {
        self.lock.lock()
        if let secret {
            self.secrets[account] = secret
        } else {
            self.secrets.removeValue(forKey: account)
        }
        self.lock.unlock()
    }

    func secret(account: String = "antigravity") -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.secrets[account]
    }

    func setWriteError(_ error: Error?) {
        self.lock.lock()
        self.writeError = error
        self.lock.unlock()
    }

    func setReadError(_ error: Error?, account: String) {
        self.lock.lock()
        if let error {
            self.readErrors[account] = error
        } else {
            self.readErrors.removeValue(forKey: account)
        }
        self.lock.unlock()
    }
}

final class AntigravityAccountTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        self.home = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenBarAccounts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home = self.home {
            try? FileManager.default.removeItem(at: home)
        }
        try super.tearDownWithError()
    }

    private func makePaths(extra: [String: String] = [:]) -> Paths {
        var environment: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TOKENBAR_HOME": self.home.path,
            "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1",
        ]
        for (key, value) in extra {
            environment[key] = value
        }
        return Paths(home: self.home, environment: environment)
    }

    private func nestedToken(
        email: String,
        refreshToken: String,
        accessToken: String = "access-token") -> [String: Any]
    {
        [
            "token": [
                "access_token": accessToken,
                "token_type": "Bearer",
                "refresh_token": refreshToken,
                "expiry": "2030-01-01T00:00:00Z",
            ],
            "auth_method": "oauth",
            "id_token_email": email,
        ]
    }

    private func unifiedToken(
        email: String,
        refreshToken: String,
        accessToken: String = "access-token",
        writerID: String = "writer-id") -> [String: Any]
    {
        [
            "token": [
                "access_token": accessToken,
                "token_type": "Bearer",
                "refresh_token": refreshToken,
                "expiry": "2030-01-01T00:00:00Z",
            ],
            "auth_method": "consumer",
            "id_token_email": email,
            "unified": true,
            "writer_id": writerID,
        ]
    }

    private func writeToken(_ token: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: token, options: [.prettyPrinted])
        try data.write(to: url)
    }

    private func readToken(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func writeUnifiedFlag(_ paths: Paths) throws {
        let url = paths.antigravityUnifiedSessionFile
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data().write(to: url)
    }

    private func storedKinds(_ paths: Paths) throws -> [String: String] {
        let data = try Data(contentsOf: paths.antigravityAccountsFile)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let accounts = root["accounts"] as? [[String: Any]] ?? []
        var result: [String: String] = [:]
        for account in accounts {
            let email = account["email"] as? String ?? ""
            result[email] = account["kind"] as? String
        }
        return result
    }

    private func fakeJWT(email: String) -> String {
        func encode(_ object: [String: Any]) -> String {
            let data = try! JSONSerialization.data(withJSONObject: object)
            return data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = encode(["alg": "none", "typ": "JWT"])
        let payload = encode(["email": email, "sub": "user"])
        return "\(header).\(payload).signature"
    }

    func testTokenCodecHandlesKeychainEnvelopeAndLegacyFile() throws {
        let token = self.nestedToken(
            email: "ignored@example.com",
            refreshToken: "refresh-new",
            accessToken: "access-new")
        let idToken = self.fakeJWT(email: "new@example.com")
        var tokenWithJWT = token
        tokenWithJWT.removeValue(forKey: "id_token_email")
        tokenWithJWT["id_token"] = idToken

        let encoded = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            tokenWithJWT,
            preserving: [
                "token": ["refresh_token": "refresh-new"],
                "user_tier": "ultra",
                "id_token_email": "stale@example.com",
            ],
            kind: .legacy))
        XCTAssertTrue(encoded.hasPrefix(AntigravityTokenCodec.keychainPrefix))

        let decoded = try XCTUnwrap(AntigravityTokenCodec.decodeSecret(encoded))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(decoded), "refresh-new")
        XCTAssertEqual(AntigravityTokenCodec.identityEmail(decoded), "new@example.com")
        XCTAssertEqual(decoded["user_tier"] as? String, "ultra")
        XCTAssertNil(decoded["id_token_email"])
        XCTAssertFalse(AntigravityTokenCodec.isUnified(decoded))

        let unified = self.unifiedToken(
            email: "unified@example.com",
            refreshToken: "refresh-unified",
            writerID: "writer-unified")
        let encodedUnified = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            unified,
            preserving: nil,
            kind: .unified))
        let decodedUnified = try XCTUnwrap(AntigravityTokenCodec.decodeSecret(encodedUnified))
        XCTAssertTrue(AntigravityTokenCodec.isUnified(decodedUnified))
        XCTAssertEqual(decodedUnified["writer_id"] as? String, "writer-unified")

        let legacyOverUnified = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            token,
            preserving: [
                "token": ["refresh_token": "refresh-new"],
                "unified": true,
                "writer_id": "stale-writer",
            ],
            kind: .legacy))
        let decodedLegacyOverUnified = try XCTUnwrap(
            AntigravityTokenCodec.decodeSecret(legacyOverUnified))
        XCTAssertFalse(AntigravityTokenCodec.isUnified(decodedLegacyOverUnified))
        XCTAssertNil(decodedLegacyOverUnified["writer_id"])

        let legacy: [String: Any] = [
            "access_token": "legacy-access",
            "refresh_token": "legacy-refresh",
            "token_type": "Bearer",
            "expiry_date": 1_893_456_000_000 as NSNumber,
            "id_token": self.fakeJWT(email: "legacy@example.com"),
        ]
        let normalized = try XCTUnwrap(AntigravityTokenCodec.normalize(legacy))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(normalized), "legacy-refresh")
        XCTAssertEqual(AntigravityTokenCodec.identityEmail(normalized), "legacy@example.com")
        let nested = try XCTUnwrap(normalized["token"] as? [String: Any])
        XCTAssertNotNil(nested["expiry"])
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        let decodedLegacy = try XCTUnwrap(AntigravityTokenCodec.decodeSecret(
            String(data: legacyData, encoding: .utf8)!))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(decodedLegacy), "legacy-refresh")
        XCTAssertEqual(AntigravityTokenCodec.identityEmail(decodedLegacy), "legacy@example.com")
    }

    func testFileAccountAdoptionAndSwitch() throws {
        let paths = self.makePaths()
        try self.writeToken(
            self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice"),
            to: paths.antigravityTokenFile)

        let manager = AntigravityAccountManager(paths: paths)
        let adopted = try manager.syncLiveAccount()
        XCTAssertEqual(adopted.accounts.map(\.email), ["alice@example.com"])
        XCTAssertEqual(adopted.currentID, "alice@example.com")
        XCTAssertEqual(try self.storedKinds(paths), ["alice@example.com": "legacy"])

        // Simulate a second official `agy login` replacing the live token.
        try self.writeToken(
            self.nestedToken(email: "bob@example.com", refreshToken: "refresh-bob"),
            to: paths.antigravityTokenFile)
        let withTwo = try manager.syncLiveAccount()
        XCTAssertEqual(withTwo.accounts.map(\.email), ["alice@example.com", "bob@example.com"])
        XCTAssertEqual(withTwo.currentID, "bob@example.com")

        let switched = try manager.switchAccount(to: "alice@example.com")
        XCTAssertEqual(switched.currentID, "alice@example.com")
        let live = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(live), "refresh-alice")

        let reloaded = try manager.storedSnapshot()
        XCTAssertEqual(reloaded.accounts.map(\.email), ["alice@example.com", "bob@example.com"])
        XCTAssertEqual(reloaded.currentID, "alice@example.com")

        let attributes = try FileManager.default.attributesOfItem(
            atPath: paths.antigravityAccountsFile.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(permissions, 0o600)

        let switchedBack = try manager.switchAccount(to: "bob@example.com")
        XCTAssertEqual(switchedBack.currentID, "bob@example.com")
        let liveBack = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(liveBack), "refresh-bob")
    }

    func testFileModeUnifiedTokenSwitchManagesSessionFlag() throws {
        let paths = self.makePaths()
        try self.writeToken(
            self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice"),
            to: paths.antigravityTokenFile)
        let manager = AntigravityAccountManager(paths: paths)
        _ = try manager.syncLiveAccount()

        // The unified login flow writes `unified: true` to the same token file.
        try self.writeToken(
            self.unifiedToken(
                email: "bob@example.com",
                refreshToken: "refresh-bob",
                writerID: "writer-bob"),
            to: paths.antigravityTokenFile)
        let withTwo = try manager.syncLiveAccount()
        XCTAssertEqual(withTwo.accounts.map(\.email), ["alice@example.com", "bob@example.com"])
        XCTAssertEqual(withTwo.currentID, "bob@example.com")
        XCTAssertEqual(try self.storedKinds(paths), [
            "alice@example.com": "legacy",
            "bob@example.com": "unified",
        ])

        let switchedToLegacy = try manager.switchAccount(to: "alice@example.com")
        XCTAssertEqual(switchedToLegacy.currentID, "alice@example.com")
        let legacyLive = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(legacyLive), "refresh-alice")
        XCTAssertFalse(AntigravityTokenCodec.isUnified(legacyLive))
        XCTAssertNil(legacyLive["writer_id"])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: paths.antigravityUnifiedSessionFile.path))

        let switchedToUnified = try manager.switchAccount(to: "bob@example.com")
        XCTAssertEqual(switchedToUnified.currentID, "bob@example.com")
        let unifiedLive = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(unifiedLive), "refresh-bob")
        XCTAssertTrue(AntigravityTokenCodec.isUnified(unifiedLive))
        XCTAssertEqual(unifiedLive["writer_id"] as? String, "writer-bob")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: paths.antigravityUnifiedSessionFile.path))
        let flagAttributes = try FileManager.default.attributesOfItem(
            atPath: paths.antigravityUnifiedSessionFile.path)
        let flagPermissions = (flagAttributes[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(flagPermissions, 0o600)
    }

    func testSameEmailUnifiedLoginUpdatesKindWithoutDuplicate() throws {
        let paths = self.makePaths()
        try self.writeToken(
            self.nestedToken(email: "alice@example.com", refreshToken: "refresh-legacy"),
            to: paths.antigravityTokenFile)
        let manager = AntigravityAccountManager(paths: paths)
        _ = try manager.syncLiveAccount()

        try self.writeToken(
            self.unifiedToken(email: "alice@example.com", refreshToken: "refresh-unified"),
            to: paths.antigravityTokenFile)
        let synced = try manager.syncLiveAccount()
        XCTAssertEqual(synced.accounts.map(\.email), ["alice@example.com"])
        XCTAssertEqual(synced.currentID, "alice@example.com")
        XCTAssertEqual(try self.storedKinds(paths), ["alice@example.com": "unified"])
    }

    func testKeychainModePreservesMetadataAndSwitches() throws {
        let paths = self.makePaths()
        let tokenA = self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice")
        let tokenB = self.nestedToken(email: "bob@example.com", refreshToken: "refresh-bob")
        var tokenAWithTier = tokenA
        tokenAWithTier["user_tier"] = "ultra"
        let secretA = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            tokenAWithTier,
            preserving: nil,
            kind: .legacy))
        let keychain = FakeAntigravityKeychain(secret: secretA)

        try self.writeToken(tokenAWithTier, to: paths.antigravityTokenFile)
        let manager = AntigravityAccountManager(paths: paths, keychainClient: keychain)

        let adopted = try manager.syncLiveAccount()
        XCTAssertEqual(adopted.currentID, "alice@example.com")

        let secretB = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            tokenB,
            preserving: ["user_tier": "pro"],
            kind: .legacy))
        keychain.replaceSecret(secretB)
        let withTwo = try manager.syncLiveAccount()
        XCTAssertEqual(withTwo.accounts.map(\.email), ["alice@example.com", "bob@example.com"])
        XCTAssertEqual(withTwo.currentID, "bob@example.com")

        let switched = try manager.switchAccount(to: "alice@example.com")
        XCTAssertEqual(switched.currentID, "alice@example.com")

        let keychainSecret = try XCTUnwrap(keychain.secret(account: "antigravity"))
        let decodedKeychain = try XCTUnwrap(AntigravityTokenCodec.decodeSecret(keychainSecret))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(decodedKeychain), "refresh-alice")
        XCTAssertEqual(AntigravityTokenCodec.identityEmail(decodedKeychain), "alice@example.com")
        XCTAssertEqual(decodedKeychain["user_tier"] as? String, "ultra")
        XCTAssertFalse(AntigravityTokenCodec.isUnified(decodedKeychain))

        let mirrored = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(mirrored), "refresh-alice")

        keychain.setWriteError(AntigravityAccountError.keychain("locked"))
        XCTAssertThrowsError(try manager.switchAccount(to: "bob@example.com")) { error in
            XCTAssertEqual(
                error as? AntigravityAccountError,
                .keychain("locked"))
        }
        XCTAssertEqual(try manager.storedSnapshot().currentID, "alice@example.com")

        keychain.setWriteError(nil)
        _ = try manager.switchAccount(to: "bob@example.com")
        let bobSecret = try XCTUnwrap(keychain.secret(account: "antigravity"))
        let decodedBob = try XCTUnwrap(AntigravityTokenCodec.decodeSecret(bobSecret))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(decodedBob), "refresh-bob")
        XCTAssertNil(decodedBob["user_tier"])
    }

    func testUnifiedKeychainAccountIsPreferredAndSwitches() throws {
        let paths = self.makePaths()
        let alice = self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice")
        let bobUnified = self.unifiedToken(
            email: "bob@example.com",
            refreshToken: "refresh-bob",
            writerID: "writer-bob")
        let aliceSecret = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            alice,
            preserving: nil,
            kind: .legacy))
        let keychain = FakeAntigravityKeychain(secret: aliceSecret)
        let manager = AntigravityAccountManager(paths: paths, keychainClient: keychain)

        let adopted = try manager.syncLiveAccount()
        XCTAssertEqual(adopted.accounts.map(\.email), ["alice@example.com"])
        XCTAssertEqual(adopted.currentID, "alice@example.com")
        XCTAssertEqual(try self.storedKinds(paths), ["alice@example.com": "legacy"])

        // A unified `agy login` adds the `gemini` / `antigravity-unified` item.
        let bobSecret = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            bobUnified,
            preserving: nil,
            kind: .unified))
        keychain.replaceSecret(bobSecret, account: "antigravity-unified")
        try self.writeUnifiedFlag(paths)

        let withTwo = try manager.syncLiveAccount()
        XCTAssertEqual(withTwo.accounts.map(\.email), ["alice@example.com", "bob@example.com"])
        XCTAssertEqual(withTwo.currentID, "bob@example.com")
        XCTAssertEqual(try self.storedKinds(paths), [
            "alice@example.com": "legacy",
            "bob@example.com": "unified",
        ])

        let switchedToLegacy = try manager.switchAccount(to: "alice@example.com")
        XCTAssertEqual(switchedToLegacy.currentID, "alice@example.com")
        let writtenLegacy = try XCTUnwrap(keychain.secret(account: "antigravity"))
        let decodedLegacy = try XCTUnwrap(AntigravityTokenCodec.decodeSecret(writtenLegacy))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(decodedLegacy), "refresh-alice")
        XCTAssertFalse(AntigravityTokenCodec.isUnified(decodedLegacy))
        XCTAssertNil(keychain.secret(account: "antigravity-unified"))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: paths.antigravityUnifiedSessionFile.path))

        let switchedToUnified = try manager.switchAccount(to: "bob@example.com")
        XCTAssertEqual(switchedToUnified.currentID, "bob@example.com")
        let writtenUnified = try XCTUnwrap(keychain.secret(account: "antigravity-unified"))
        let decodedUnified = try XCTUnwrap(AntigravityTokenCodec.decodeSecret(writtenUnified))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(decodedUnified), "refresh-bob")
        XCTAssertTrue(AntigravityTokenCodec.isUnified(decodedUnified))
        XCTAssertEqual(decodedUnified["writer_id"] as? String, "writer-bob")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: paths.antigravityUnifiedSessionFile.path))

        let stillLegacy = try XCTUnwrap(keychain.secret(account: "antigravity"))
        let decodedStillLegacy = try XCTUnwrap(
            AntigravityTokenCodec.decodeSecret(stillLegacy))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(decodedStillLegacy), "refresh-alice")
    }

    func testAddAccountRunsOfficialLoginAndSavesAccount() async throws {
        let fakeAgy = self.home.appendingPathComponent("bin/agy")
        let tokenB = self.nestedToken(email: "bob@example.com", refreshToken: "refresh-bob")
        let jsonB = try XCTUnwrap(String(
            data: JSONSerialization.data(withJSONObject: tokenB, options: [.sortedKeys]),
            encoding: .utf8))
        let script = """
        #!/bin/sh
        if [ "$1" = "login" ]; then
          mkdir -p "$HOME/.gemini/antigravity-cli"
          printf '%s' '\(jsonB)' > "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
          exit 0
        fi
        exit 1
        """
        try FileManager.default.createDirectory(
            at: fakeAgy.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(script.utf8).write(to: fakeAgy)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeAgy.path)

        let paths = self.makePaths(extra: ["ANTIGRAVITY_CLI_PATH": fakeAgy.path])
        try self.writeToken(
            self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice"),
            to: paths.antigravityTokenFile)

        let manager = AntigravityAccountManager(paths: paths)
        _ = try manager.syncLiveAccount()
        let afterLogin = try await manager.addAccount()

        XCTAssertEqual(afterLogin.accounts.map(\.email), ["alice@example.com", "bob@example.com"])
        XCTAssertEqual(afterLogin.currentID, "bob@example.com")
        let live = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(live), "refresh-bob")
        XCTAssertFalse(AntigravityTokenCodec.isUnified(live))
    }

    func testAddAccountAdoptsUnifiedLogin() async throws {
        let fakeAgy = self.home.appendingPathComponent("bin/agy")
        let tokenB = self.unifiedToken(
            email: "bob@example.com",
            refreshToken: "refresh-bob",
            writerID: "writer-bob")
        let jsonB = try XCTUnwrap(String(
            data: JSONSerialization.data(withJSONObject: tokenB, options: [.sortedKeys]),
            encoding: .utf8))
        let script = """
        #!/bin/sh
        if [ "$1" = "login" ]; then
          mkdir -p "$HOME/.gemini/antigravity-cli"
          printf '%s' '\(jsonB)' > "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
          : > "$HOME/.gemini/antigravity-unified-session"
          exit 0
        fi
        exit 1
        """
        try FileManager.default.createDirectory(
            at: fakeAgy.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(script.utf8).write(to: fakeAgy)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeAgy.path)

        let paths = self.makePaths(extra: ["ANTIGRAVITY_CLI_PATH": fakeAgy.path])
        try self.writeToken(
            self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice"),
            to: paths.antigravityTokenFile)

        let manager = AntigravityAccountManager(paths: paths)
        _ = try manager.syncLiveAccount()
        let afterLogin = try await manager.addAccount()

        XCTAssertEqual(afterLogin.accounts.map(\.email), ["alice@example.com", "bob@example.com"])
        XCTAssertEqual(afterLogin.currentID, "bob@example.com")
        XCTAssertEqual(try self.storedKinds(paths), [
            "alice@example.com": "legacy",
            "bob@example.com": "unified",
        ])
        let live = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(live), "refresh-bob")
        XCTAssertTrue(AntigravityTokenCodec.isUnified(live))
    }

    func testFailedAddAccountRestoresPreviousLogin() async throws {
        let fakeAgy = self.home.appendingPathComponent("bin/agy")
        let script = """
        #!/bin/sh
        if [ "$1" = "login" ]; then
          rm -f "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
          exit 3
        fi
        exit 1
        """
        try FileManager.default.createDirectory(
            at: fakeAgy.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(script.utf8).write(to: fakeAgy)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeAgy.path)

        let paths = self.makePaths(extra: ["ANTIGRAVITY_CLI_PATH": fakeAgy.path])
        try self.writeToken(
            self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice"),
            to: paths.antigravityTokenFile)

        let manager = AntigravityAccountManager(paths: paths)
        _ = try manager.syncLiveAccount()

        do {
            _ = try await manager.addAccount()
            XCTFail("addAccount should fail when agy login exits non-zero")
        } catch let error as AntigravityAccountError {
            XCTAssertEqual(error, .loginFailed(3))
        }

        let restored = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(restored), "refresh-alice")
        let snapshot = try manager.syncLiveAccount()
        XCTAssertEqual(snapshot.currentID, "alice@example.com")
        XCTAssertEqual(snapshot.accounts.map(\.email), ["alice@example.com"])
    }

    func testFailedAddAccountRestoresUnifiedLogin() async throws {
        let fakeAgy = self.home.appendingPathComponent("bin/agy")
        let script = """
        #!/bin/sh
        if [ "$1" = "login" ]; then
          rm -f "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
          rm -f "$HOME/.gemini/antigravity-unified-session"
          exit 4
        fi
        exit 1
        """
        try FileManager.default.createDirectory(
            at: fakeAgy.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(script.utf8).write(to: fakeAgy)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeAgy.path)

        let paths = self.makePaths(extra: ["ANTIGRAVITY_CLI_PATH": fakeAgy.path])
        try self.writeToken(
            self.unifiedToken(
                email: "alice@example.com",
                refreshToken: "refresh-alice",
                writerID: "writer-alice"),
            to: paths.antigravityTokenFile)
        try self.writeUnifiedFlag(paths)

        let manager = AntigravityAccountManager(paths: paths)
        _ = try manager.syncLiveAccount()

        do {
            _ = try await manager.addAccount()
            XCTFail("addAccount should fail when agy login exits non-zero")
        } catch let error as AntigravityAccountError {
            XCTAssertEqual(error, .loginFailed(4))
        }

        let restored = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(restored), "refresh-alice")
        XCTAssertTrue(AntigravityTokenCodec.isUnified(restored))
        XCTAssertEqual(restored["writer_id"] as? String, "writer-alice")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: paths.antigravityUnifiedSessionFile.path))
        let snapshot = try manager.syncLiveAccount()
        XCTAssertEqual(snapshot.currentID, "alice@example.com")
        XCTAssertEqual(snapshot.accounts.map(\.email), ["alice@example.com"])
    }

    func testUnifiedKeychainReadErrorDoesNotFallBackToLegacy() throws {
        let paths = self.makePaths()
        let alice = self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice")
        let aliceSecret = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            alice,
            preserving: nil,
            kind: .legacy))
        let keychain = FakeAntigravityKeychain(secret: aliceSecret)
        keychain.setReadError(
            AntigravityAccountError.keychain("locked"),
            account: "antigravity-unified")
        let manager = AntigravityAccountManager(paths: paths, keychainClient: keychain)

        XCTAssertThrowsError(try manager.syncLiveAccount()) { error in
            XCTAssertEqual(error as? AntigravityAccountError, .keychain("locked"))
        }
        XCTAssertTrue(try manager.storedSnapshot().accounts.isEmpty)
    }

    func testLegacyVersionOneSnapshotMigratesToVersionTwo() throws {
        let paths = self.makePaths()
        let alice = self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice")
        try self.writeToken(alice, to: paths.antigravityTokenFile)
        let root: [String: Any] = [
            "version": 1,
            "currentID": "alice@example.com",
            "accounts": [[
                "id": "alice@example.com",
                "email": "alice@example.com",
                "token": alice,
                "addedAt": 1_700_000_000.0,
                "updatedAt": 1_700_000_000.0,
            ]],
        ]
        try FileManager.default.createDirectory(
            at: paths.antigravityAccountsFile.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let legacyData = try JSONSerialization.data(withJSONObject: root)
        try legacyData.write(to: paths.antigravityAccountsFile)

        let manager = AntigravityAccountManager(paths: paths)
        let snapshot = try manager.syncLiveAccount()
        XCTAssertEqual(snapshot.accounts.map(\.email), ["alice@example.com"])
        XCTAssertEqual(snapshot.currentID, "alice@example.com")

        let migratedData = try Data(contentsOf: paths.antigravityAccountsFile)
        let migrated = try XCTUnwrap(
            JSONSerialization.jsonObject(with: migratedData) as? [String: Any])
        XCTAssertEqual((migrated["version"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual(try self.storedKinds(paths), ["alice@example.com": "legacy"])
    }

    func testFailedAddAccountWithoutPreviousLoginClearsCredential() async throws {
        let fakeAgy = self.home.appendingPathComponent("bin/agy")
        let tokenB = self.unifiedToken(email: "bob@example.com", refreshToken: "refresh-bob")
        let jsonB = try XCTUnwrap(String(
            data: JSONSerialization.data(withJSONObject: tokenB, options: [.sortedKeys]),
            encoding: .utf8))
        let script = """
        #!/bin/sh
        if [ "$1" = "login" ]; then
          mkdir -p "$HOME/.gemini/antigravity-cli"
          printf '%s' '\(jsonB)' > "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
          : > "$HOME/.gemini/antigravity-unified-session"
          exit 3
        fi
        exit 1
        """
        try FileManager.default.createDirectory(
            at: fakeAgy.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(script.utf8).write(to: fakeAgy)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeAgy.path)

        let paths = self.makePaths(extra: ["ANTIGRAVITY_CLI_PATH": fakeAgy.path])
        let manager = AntigravityAccountManager(paths: paths)
        XCTAssertTrue(try manager.storedSnapshot().accounts.isEmpty)

        do {
            _ = try await manager.addAccount()
            XCTFail("addAccount should fail when agy login exits non-zero")
        } catch let error as AntigravityAccountError {
            XCTAssertEqual(error, .loginFailed(3))
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.antigravityTokenFile.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: paths.antigravityUnifiedSessionFile.path))
        let snapshot = try manager.syncLiveAccount()
        XCTAssertTrue(snapshot.accounts.isEmpty)
        XCTAssertNil(snapshot.currentID)
    }

    func testCancelledAddAccountRestoresPreviousLogin() async throws {
        let fakeAgy = self.home.appendingPathComponent("bin/agy")
        let script = """
        #!/bin/sh
        if [ "$1" = "login" ]; then
          rm -f "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
          sleep 10
          exit 0
        fi
        exit 1
        """
        try FileManager.default.createDirectory(
            at: fakeAgy.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(script.utf8).write(to: fakeAgy)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeAgy.path)

        let paths = self.makePaths(extra: ["ANTIGRAVITY_CLI_PATH": fakeAgy.path])
        try self.writeToken(
            self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice"),
            to: paths.antigravityTokenFile)

        let manager = AntigravityAccountManager(paths: paths)
        _ = try manager.syncLiveAccount()

        let task = Task {
            try await manager.addAccount()
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("addAccount should be cancelled")
        } catch let error as AntigravityAccountError {
            XCTAssertEqual(error, .cancelled)
        }

        let restored = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(restored), "refresh-alice")
        let snapshot = try manager.syncLiveAccount()
        XCTAssertEqual(snapshot.currentID, "alice@example.com")
    }

    @MainActor
    func testUsageStoreSwitchRefreshesAntigravityAccount() async throws {
        let fakeAgy = self.home.appendingPathComponent("bin/agy")
        let antigravityJSON = """
        {"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.8,"reset_time":"2026-11-22T05:00:00Z"}]}]}}}
        """
        let script = """
        #!/bin/sh
        printf '%s' '\(antigravityJSON)'
        """
        try FileManager.default.createDirectory(
            at: fakeAgy.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(script.utf8).write(to: fakeAgy)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeAgy.path)

        let paths = self.makePaths(extra: ["ANTIGRAVITY_CLI_PATH": fakeAgy.path])
        try self.writeToken(
            self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice"),
            to: paths.antigravityTokenFile)

        let suiteName = "TokenBarAccountTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = UsageStore(
            paths: paths,
            adapters: [AntigravityProvider(paths: paths)],
            defaults: defaults)
        await store.refresh(manual: false)
        XCTAssertEqual(store.antigravityAccounts.accounts.map(\.email), ["alice@example.com"])
        XCTAssertEqual(store.antigravityAccounts.currentID, "alice@example.com")

        try self.writeToken(
            self.unifiedToken(
                email: "bob@example.com",
                refreshToken: "refresh-bob",
                writerID: "writer-bob"),
            to: paths.antigravityTokenFile)
        await store.refresh(manual: false)
        XCTAssertEqual(store.antigravityAccounts.accounts.map(\.email), [
            "alice@example.com",
            "bob@example.com",
        ])
        XCTAssertEqual(store.antigravityAccounts.currentID, "bob@example.com")
        XCTAssertEqual(store.activeReports.count, 1)

        await store.switchAntigravityAccount("alice@example.com")
        XCTAssertEqual(store.antigravityAccounts.currentID, "alice@example.com")
        let live = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(live), "refresh-alice")
        XCTAssertFalse(AntigravityTokenCodec.isUnified(live))
        XCTAssertEqual(store.activeReports.first?.state.snapshot?.windows.first?.usedPercent ?? -1, 20, accuracy: 0.001)
    }
}
