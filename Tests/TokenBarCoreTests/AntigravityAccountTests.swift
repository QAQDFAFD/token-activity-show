import XCTest
@testable import TokenBarCore

final class FakeAntigravityKeychain: AntigravityKeychainClient, @unchecked Sendable {
    private let lock = NSLock()
    private var secret: String?
    private var writeError: Error?

    init(secret: String? = nil) {
        self.secret = secret
    }

    func readSecret() throws -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.secret
    }

    func writeSecret(_ secret: String) throws {
        self.lock.lock()
        defer { self.lock.unlock() }
        if let writeError {
            throw writeError
        }
        self.secret = secret
    }

    func deleteSecret() throws {
        self.lock.lock()
        defer { self.lock.unlock() }
        if let writeError {
            throw writeError
        }
        self.secret = nil
    }

    func replaceSecret(_ secret: String?) {
        self.lock.lock()
        self.secret = secret
        self.lock.unlock()
    }

    func setWriteError(_ error: Error?) {
        self.lock.lock()
        self.writeError = error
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
                "user_tier": "ultra",
                "id_token_email": "stale@example.com",
            ]))
        XCTAssertTrue(encoded.hasPrefix(AntigravityTokenCodec.keychainPrefix))

        let decoded = try XCTUnwrap(AntigravityTokenCodec.decodeSecret(encoded))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(decoded), "refresh-new")
        XCTAssertEqual(AntigravityTokenCodec.identityEmail(decoded), "new@example.com")
        XCTAssertEqual(decoded["user_tier"] as? String, "ultra")
        XCTAssertNil(decoded["id_token_email"])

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

    func testKeychainModePreservesMetadataAndSwitches() throws {
        let paths = self.makePaths()
        let tokenA = self.nestedToken(email: "alice@example.com", refreshToken: "refresh-alice")
        let tokenB = self.nestedToken(email: "bob@example.com", refreshToken: "refresh-bob")
        let secretA = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            tokenA,
            preserving: ["user_tier": "ultra"]))
        let keychain = FakeAntigravityKeychain(secret: secretA)

        try self.writeToken(tokenA, to: paths.antigravityTokenFile)
        let manager = AntigravityAccountManager(paths: paths, keychainClient: keychain)

        let adopted = try manager.syncLiveAccount()
        XCTAssertEqual(adopted.currentID, "alice@example.com")

        let secretB = try XCTUnwrap(AntigravityTokenCodec.encodeSecret(
            tokenB,
            preserving: ["user_tier": "pro"]))
        keychain.replaceSecret(secretB)
        let withTwo = try manager.syncLiveAccount()
        XCTAssertEqual(withTwo.accounts.map(\.email), ["alice@example.com", "bob@example.com"])
        XCTAssertEqual(withTwo.currentID, "bob@example.com")

        let switched = try manager.switchAccount(to: "alice@example.com")
        XCTAssertEqual(switched.currentID, "alice@example.com")

        let keychainSecret = try XCTUnwrap(try keychain.readSecret())
        let decodedKeychain = try XCTUnwrap(AntigravityTokenCodec.decodeSecret(keychainSecret))
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(decodedKeychain), "refresh-alice")
        XCTAssertEqual(AntigravityTokenCodec.identityEmail(decodedKeychain), "alice@example.com")
        XCTAssertEqual(decodedKeychain["user_tier"] as? String, "ultra")

        let mirrored = try self.readToken(at: paths.antigravityTokenFile)
        XCTAssertEqual(AntigravityTokenCodec.refreshToken(mirrored), "refresh-alice")

        keychain.setWriteError(AntigravityAccountError.keychain("locked"))
        XCTAssertThrowsError(try manager.switchAccount(to: "bob@example.com")) { error in
            XCTAssertEqual(
                error as? AntigravityAccountError,
                .keychain("locked"))
        }
        XCTAssertEqual(try manager.storedSnapshot().currentID, "alice@example.com")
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

    func testFailedAddAccountWithoutPreviousLoginClearsCredential() async throws {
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
            self.nestedToken(email: "bob@example.com", refreshToken: "refresh-bob"),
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
        XCTAssertEqual(store.activeReports.first?.state.snapshot?.windows.first?.usedPercent ?? -1, 20, accuracy: 0.001)
    }
}
