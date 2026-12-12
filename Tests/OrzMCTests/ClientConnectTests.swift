import Foundation
import Testing

@testable import Game
@testable import OrzMC

/// 客户端直连（规范 `docs/spec/behavior.md` B12）—— 与 Python `orzmc/domain/connect.py` 同语义。
@Suite struct ClientConnectTests {
    // MARK: - 目标解析

    @Test func hostOnlyDefaultsTo25565() throws {
        let target = try ClientConnect.parseTarget("example.com")
        #expect(target.host == "example.com")
        #expect(target.port == 25565)
        // 端口总是显式输出（B12「地址归一」）
        #expect(target.address == "example.com:25565")
    }

    @Test func explicitPort() throws {
        let target = try ClientConnect.parseTarget("example.com:25566")
        #expect(target.host == "example.com")
        #expect(target.port == 25566)
        #expect(target.address == "example.com:25566")
    }

    @Test func ipv6NeedsBracketsAndGetsThemBack() throws {
        let loopback = try ClientConnect.parseTarget("[::1]")
        #expect(loopback.address == "[::1]:25565")
        let target = try ClientConnect.parseTarget("[2001:db8::1]:25566")
        #expect(target.host == "2001:db8::1")
        #expect(target.address == "[2001:db8::1]:25566")
    }

    @Test func hostCaseIsKeptVerbatim() throws {
        let target = try ClientConnect.parseTarget("mc.Example.COM:25565")
        #expect(target.host == "mc.Example.COM")
    }

    @Test func invalidTargetsAreUsageErrors() {
        let cases: [(String, String)] = [
            ("", "不能为空"),
            ("   ", "不能为空"),
            ("exa mple.com", "空白"),
            ("minecraft://example.com", "协议前缀"),
            (":25565", "缺少主机名"),
            ("example.com:abc", "端口必须是整数"),
            ("example.com:0", "端口越界"),
            ("example.com:65536", "端口越界"),
            ("::1", "方括号"),
            ("[::1", "缺少 ']'"),
            ("[::1]x", "']' 之后"),
        ]
        for (text, hint) in cases {
            do {
                _ = try ClientConnect.parseTarget(text)
                Issue.record("期望 E_USAGE：\(text)")
            } catch let error as ClientConnectError {
                #expect(error.code == "E_USAGE")
                #expect(error.message.contains(hint), "目标 \(text) 的提示应含 \(hint)，实际 \(error.message)")
            } catch {
                Issue.record("意外错误：\(error)")
            }
        }
    }

    // MARK: - 参数族

    @Test func boundaryIs120() throws {
        let cases: [(String?, String, String)] = [
            ("1.16.5", "legacy", "version<=1.19"),
            ("1.19.4", "legacy", "version<=1.19"),
            ("1.20", "quick-play", "version>=1.20"),
            ("1.20.4", "quick-play", "version>=1.20"),
            ("26.3", "quick-play", "version>=1.20"),
            ("26.4.1-rc-1", "quick-play", "version>=1.20"),
            ("1.20-pre1", "quick-play", "version>=1.20"),
            ("23w14a", "quick-play", "unknown-version"),
            (nil, "quick-play", "unknown-version"),
        ]
        for (version, mode, reason) in cases {
            let resolved = try ClientConnect.resolveMode(version: version)
            #expect(resolved.mode == mode, "版本 \(version ?? "nil") 的参数族")
            #expect(resolved.reason == reason, "版本 \(version ?? "nil") 的依据")
        }
    }

    @Test func forcedOverrideWins() throws {
        let legacy = try ClientConnect.resolveMode(version: "1.20.4", override: "legacy")
        #expect(legacy.mode == "legacy")
        #expect(legacy.reason == "forced")
        let quick = try ClientConnect.resolveMode(version: "1.16.5", override: "quick-play")
        #expect(quick.mode == "quick-play")
    }

    @Test func unknownOverrideIsUsageError() {
        do {
            _ = try ClientConnect.resolveMode(version: "1.20.4", override: "auto2")
            Issue.record("期望 E_USAGE")
        } catch let error as ClientConnectError {
            #expect(error.code == "E_USAGE")
            #expect(error.message.contains("auto|quick-play|legacy"))
        } catch {
            Issue.record("意外错误：\(error)")
        }
    }

    // MARK: - 参数拼装

    @Test func quickPlayUsesSingleAddressToken() throws {
        let target = try ClientConnect.parseTarget("example.com:25566")
        let args = try ClientConnect.args(for: target, mode: "quick-play")
        #expect(args == ["--quickPlayMultiplayer", "example.com:25566"])
    }

    @Test func quickPlayNeverPassesQuickPlayPath() throws {
        let target = try ClientConnect.parseTarget("example.com")
        let args = try ClientConnect.args(for: target, mode: "quick-play")
        #expect(!args.contains("--quickPlayPath"))
    }

    @Test func legacySplitsHostAndPort() throws {
        let target = try ClientConnect.parseTarget("example.com")
        let args = try ClientConnect.args(for: target, mode: "legacy")
        #expect(args == ["--server", "example.com", "--port", "25565"])
    }

    @Test func legacyRejectsIPv6Explicitly() throws {
        let target = try ClientConnect.parseTarget("[::1]:25566")
        do {
            _ = try ClientConnect.args(for: target, mode: "legacy")
            Issue.record("期望 E_UNSUPPORTED")
        } catch let error as ClientConnectError {
            #expect(error.code == "E_UNSUPPORTED")
        } catch {
            Issue.record("意外错误：\(error)")
        }
    }

    // MARK: - 提示

    @Test func noNoticeForMatchingFamily() throws {
        let modern = try ClientConnect.resolveMode(version: "1.20.4")
        #expect(ClientConnect.notices(mode: modern.mode, reason: modern.reason, version: "1.20.4").isEmpty)
        let legacy = try ClientConnect.resolveMode(version: "1.19.4")
        #expect(ClientConnect.notices(mode: legacy.mode, reason: legacy.reason, version: "1.19.4").isEmpty)
    }

    @Test func unknownVersionIsAnnounced() throws {
        let resolved = try ClientConnect.resolveMode(version: "23w14a")
        let notices = ClientConnect.notices(mode: resolved.mode, reason: resolved.reason, version: "23w14a")
        #expect(notices.count == 1)
        #expect(notices.first?.contains("--connect-mode legacy") == true)
    }

    @Test func mismatchedOverrideWarnsAboutSilentIgnore() throws {
        let cases: [(String, String, Bool)] = [
            ("1.20.4", "legacy", true),
            ("26.3", "legacy", true),
            ("1.19.4", "quick-play", true),
            ("1.19.4", "legacy", false),
            ("1.20.4", "quick-play", false),
        ]
        for (version, override, expectWarning) in cases {
            let resolved = try ClientConnect.resolveMode(version: version, override: override)
            let notices = ClientConnect.notices(mode: resolved.mode, reason: resolved.reason, version: version)
            #expect(notices.isEmpty == !expectWarning, "\(version) + \(override)")
            if expectWarning {
                #expect(notices.first?.contains("静默忽略") == true)
            }
        }
    }

    // MARK: - 计划接线

    @Test func planAppendsConnectArgsAfterGameArgs() throws {
        let fixture = """
        {
          "id": "1.20.4",
          "type": "release",
          "mainClass": "net.minecraft.client.main.Main",
          "javaVersion": { "majorVersion": 17 },
          "assetIndex": { "id": "5" },
          "arguments": { "jvm": [], "game": ["--username", "${auth_player_name}"] }
        }
        """
        let version = try JSONDecoder().decode(VersionPlan.self, from: Data(fixture.utf8))
        var options = LaunchOptions()
        options.connect = try ClientConnect.resolve(requested: "example.com:25566", version: "1.20.4")
        let plan = GamePlan.planClientLaunch(
            version: version,
            root: "/tmp/orzmc",
            platform: PlanPlatform(os: "linux", arch: "x86_64"),
            options: options
        )
        #expect(Array(plan.gameArgs.suffix(2)) == ["--quickPlayMultiplayer", "example.com:25566"])
        #expect(plan.connect?.mode == "quick-play")
        #expect(plan.connect?.address == "example.com:25566")
    }

    @Test func planWithoutConnectKeepsGameArgsAndNilConnect() throws {
        let fixture = """
        {
          "id": "1.19.4",
          "type": "release",
          "mainClass": "net.minecraft.client.main.Main",
          "javaVersion": { "majorVersion": 17 },
          "arguments": { "jvm": [], "game": ["--username", "${auth_player_name}"] }
        }
        """
        let version = try JSONDecoder().decode(VersionPlan.self, from: Data(fixture.utf8))
        let plan = GamePlan.planClientLaunch(
            version: version,
            root: "/tmp/orzmc",
            platform: PlanPlatform(os: "linux", arch: "x86_64")
        )
        #expect(plan.connect == nil)
        #expect(!plan.gameArgs.contains("--server"))
    }

    @Test func legacyVersionResolvesToServerPort() throws {
        let resolved = try ClientConnect.resolve(requested: "example.com", version: "1.19.4")
        #expect(resolved.args == ["--server", "example.com", "--port", "25565"])
        #expect(resolved.plan.mode == "legacy")
    }
}
