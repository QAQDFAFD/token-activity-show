import XCTest
@testable import TokenBarCore

private struct StubProbeAdapter: ProviderAdapter {
    let info: ProviderInfo
    let detection: ProviderDetection
    let report: ProviderReport?
    let delay: Duration?

    init(
        id: ProviderID,
        detection: ProviderDetection,
        report: ProviderReport? = nil,
        delay: Duration? = nil)
    {
        self.info = ProviderCatalog.info(for: id)
        self.detection = detection
        self.report = report
        self.delay = delay
    }

    func detect() -> ProviderDetection {
        self.detection
    }

    func fetch() async -> ProviderReport {
        if let delay {
            try? await Task.sleep(for: delay)
        }
        return self.report ?? ProviderReport(
            info: self.info,
            state: .failed(message: "unexpected fetch", hint: nil))
    }
}

final class ProbeRunnerTests: XCTestCase {
    private func adapters() -> [StubProbeAdapter] {
        let codex = ProviderCatalog.info(for: .codex)
        let okReport = ProviderReport(
            info: codex,
            state: .ok(ProviderSnapshot(
                provider: .codex,
                plan: "Plus",
                windows: [
                    UsageWindow(id: "codex-primary", title: "5 小时", usedPercent: 25),
                ],
                source: "OAuth")))
        let failedReport = ProviderReport(
            info: ProviderCatalog.info(for: .claude),
            state: .failed(message: "Claude 登录已失效", hint: "运行 claude 登录"))
        return [
            StubProbeAdapter(
                id: .claude,
                detection: .available(source: "Claude Code credentials"),
                report: failedReport,
                delay: .milliseconds(60)),
            StubProbeAdapter(id: .cursor, detection: .notInstalled),
            StubProbeAdapter(
                id: .kimi,
                detection: .needsLogin(hint: "运行 kimi 登录")),
            StubProbeAdapter(
                id: .codex,
                detection: .available(source: "OAuth"),
                report: okReport),
        ]
    }

    func testTextOutputKeepsProviderOrderAndShowsAllStates() async {
        let lines = await ProbeRunner.run(adapters: self.adapters(), json: false)
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines[0].hasPrefix("claude"), lines[0])
        XCTAssertTrue(lines[0].contains("失败"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("cursor"), lines[1])
        XCTAssertTrue(lines[1].contains("未检测到"), lines[1])
        XCTAssertTrue(lines[2].hasPrefix("kimi"), lines[2])
        XCTAssertTrue(lines[2].contains("需要登录"), lines[2])
        XCTAssertTrue(lines[3].hasPrefix("codex"), lines[3])
        XCTAssertTrue(lines[3].contains("ok"), lines[3])
        XCTAssertTrue(lines[3].contains("5 小时=25%"), lines[3])
    }

    func testJSONOutputIncludesDetectionStates() async throws {
        let lines = await ProbeRunner.run(adapters: self.adapters(), json: true)
        XCTAssertEqual(lines.count, 4)

        let payloads = try lines.map { line -> [String: Any] in
            let data = Data(line.utf8)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        XCTAssertEqual(payloads[0]["provider"] as? String, "claude")
        XCTAssertEqual(payloads[0]["state"] as? String, "failed")
        XCTAssertEqual(payloads[1]["provider"] as? String, "cursor")
        XCTAssertEqual(payloads[1]["state"] as? String, "notInstalled")
        XCTAssertEqual(payloads[2]["provider"] as? String, "kimi")
        XCTAssertEqual(payloads[2]["state"] as? String, "needsLogin")
        XCTAssertEqual(payloads[2]["hint"] as? String, "运行 kimi 登录")
        XCTAssertEqual(payloads[3]["provider"] as? String, "codex")
        XCTAssertEqual(payloads[3]["state"] as? String, "ok")
    }

    func testJSONOutputHandlesMissingOptionalFields() async throws {
        let antigravity = ProviderCatalog.info(for: .antigravity)
        let adapters = [
            StubProbeAdapter(
                id: .claude,
                detection: .available(source: "test"),
                report: ProviderReport(
                    info: ProviderCatalog.info(for: .claude),
                    state: .failed(message: "HTTP 503", hint: nil))),
            StubProbeAdapter(
                id: .antigravity,
                detection: .available(source: "agy CLI"),
                report: ProviderReport(
                    info: antigravity,
                    state: .ok(ProviderSnapshot(
                        provider: .antigravity,
                        plan: nil,
                        windows: [
                            UsageWindow(id: "antigravity-gemini-weekly", title: "Gemini · 每周", usedPercent: 25),
                        ],
                        source: "agy CLI")))),
        ]

        let lines = await ProbeRunner.run(adapters: adapters, json: true)
        let payloads = try lines.map { line -> [String: Any] in
            let data = Data(line.utf8)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        XCTAssertEqual(payloads[0]["state"] as? String, "failed")
        XCTAssertEqual(payloads[0]["error"] as? String, "HTTP 503")
        XCTAssertTrue(payloads[0]["hint"] is NSNull)
        XCTAssertEqual(payloads[1]["state"] as? String, "ok")
        XCTAssertTrue(payloads[1]["plan"] is NSNull)
        XCTAssertFalse(lines.contains { $0.contains("encodeFailed") })
    }
}
