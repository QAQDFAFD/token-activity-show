# Agent / Contributor Test Rules

These rules apply to every change in this repository. A change is not complete until the required tests pass.

## Provider access rules (non-negotiable)

- 无论后续做任何优化，都不得通过反向代理、第三方中转、非官方接口或服务商官方禁止的方式查询额度。
- 例如：不得通过反向代理或中转方式查询 Antigravity / `agy` 等服务的额度；这类方式容易导致账号被封禁。
- 只能使用服务商官方客户端、官方接口或本机已登录凭据的正常读取路径；新增或修改 provider 前必须先确认方案符合服务商的使用条款。

## Required gates

- **Any code change**: `swift test` (or `make test`) must pass.
- **Provider, credential, parser, or refresh changes**: `swift test --filter EndToEndTests` must pass in addition to the full suite.
- **Menu bar layout, settings, display mode, or status item changes**:
  - `swift test --filter MenuBarLayoutTests`
  - `swift test --filter EndToEndTests`
  - `./scripts/e2e.sh`
- **Packaging, resources, Info.plist, preview rendering, or launch changes**: `./scripts/e2e.sh`.
- **Explicit command from the user**: run that exact command and report the result. Do not substitute a different test command unless the requested one cannot run; explain why.

## Full gate

Before a large change, a release, or a handoff, run:

```bash
./scripts/e2e.sh
```

This runs the complete Swift suite, builds `dist/TokenBar.app`, renders a preview with an isolated home, runs `--dump` with an isolated home, and verifies the packaged app stays running.

## Test map

| Area | Command |
| --- | --- |
| All Swift tests | `swift test` / `make test` |
| Unit and parser tests only | `swift test --skip EndToEndTests` / `make test-unit` |
| Full pipeline E2E | `swift test --filter EndToEndTests` / `make test-e2e` |
| Menu bar layout resolver | `swift test --filter MenuBarLayoutTests` |
| Provider parsing | `swift test --filter ProviderParsingTests` |
| Packaging and app smoke | `./scripts/e2e.sh` / `make e2e` |

## Environment-dependent tests

- Do not weaken or delete an E2E assertion to make a test pass. Fix the code or the fixture.
- If a test requires a local signed-in provider, use the isolated fixtures in `Tests/TokenBarCoreTests/EndToEndTests.swift` instead of real credentials.
- Never print or commit tokens, cookies, account IDs, or real session paths when debugging a failing test.
- If a test cannot run because the host lacks a required tool, report the exact blocker and run the closest available gate (for example `swift test` without the packaging smoke).
