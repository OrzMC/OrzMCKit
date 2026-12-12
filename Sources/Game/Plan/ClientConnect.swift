import Foundation

/// 客户端直连目标（规范 `docs/spec/behavior.md` B12）。
///
/// 与 Python `orzmc/domain/connect.py` **逐条对齐**：地址归一、参数族选择、参数拼装全是纯函数，
/// 启动路径只负责把结果接到 game 参数末尾。
///
/// 实测约束（别凭直觉改）：
/// - 1.19.x 及以前只认 `--server <host>` + `--port <n>`；1.20 起（含 `26.x` 新编号）只认
///   `--quickPlayMultiplayer <host:port>`。官方 `Main` 调用了 `allowsUnrecognizedOptions()`，
///   **传错族不会报错、只是静默忽略**（客户端停在主菜单）→ 必须自己判定 + 覆盖时告警。
/// - **不传 `--quickPlayPath`**：`QuickPlayLog.of(null)` 退化为 `INACTIVE`，该参数非必需。
/// - quick play 族**至多一个**：多个会让 `Main` 抛异常（启动即崩）。
public struct ClientConnectTarget: Sendable, Equatable {
    /// 用户原样输入（回显 / 排查用）。
    public let requested: String
    /// 归一化主机名（IPv6 不带方括号）。
    public let host: String
    public let port: Int

    public init(requested: String, host: String, port: Int) {
        self.requested = requested
        self.host = host
        self.port = port
    }

    /// 传给游戏的地址串：`host:port`；IPv6 走 `[host]:port`（Guava `HostAndPort` 语法）。
    public var address: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}

/// 解析 / 选择结果的形状（一致性样例断言 `connect.*`，`--json` 上报 `{mode, address}`）。
public struct ClientConnectPlan: Sendable, Equatable {
    public let requested: String
    /// 生效参数族：`quick-play` / `legacy`（`auto` 已解析完，不再出现）。
    public let mode: String
    /// 选择依据：`version>=1.20` / `version<=1.19` / `forced` / `unknown-version`。
    public let reason: String
    public let host: String
    public let port: Int
    public let address: String

    public init(
        requested: String,
        mode: String,
        reason: String,
        host: String,
        port: Int,
        address: String
    ) {
        self.requested = requested
        self.mode = mode
        self.reason = reason
        self.host = host
        self.port = port
        self.address = address
    }
}

/// 已解析的直连结果 + 要追加的游戏参数（一次性算完，启动路径不再做判断）。
public struct ClientConnectResolved: Sendable, Equatable {
    public let plan: ClientConnectPlan
    public let args: [String]

    public init(plan: ClientConnectPlan, args: [String]) {
        self.plan = plan
        self.args = args
    }
}

/// 直连错误；`code` 直接作为 CLI 错误码（`E_USAGE` / `E_UNSUPPORTED`，见 `cli-surface.md` §6.1）。
public struct ClientConnectError: Error, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String = "E_USAGE", message: String) {
        self.code = code
        self.message = message
    }
}

public enum ClientConnect {
    public static let defaultPort = 25565
    public static let modes = ["auto", "quick-play", "legacy"]
    /// 1.20 起才有 quick play（1.19.4 仍是 server/port）。
    public static let quickPlaySince = (major: 1, minor: 20)

    // MARK: - 目标解析

    /// 解析 `host` / `host:port` / `[v6]` / `[v6]:port`（端口缺省 25565，输出总是显式带端口）。
    public static func parseTarget(_ text: String) throws -> ClientConnectTarget {
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else {
            throw ClientConnectError(message: "目标不能为空或包含空白(写法: host[:port])")
        }
        guard !text.contains("://") else {
            throw ClientConnectError(message: "目标不要带协议前缀(只写 host[:port])")
        }

        var host = text
        var portText: String?
        if text.hasPrefix("[") {
            guard let end = text.firstIndex(of: "]") else {
                throw ClientConnectError(message: "IPv6 目标缺少 ']'(写法: [::1]:25565)")
            }
            host = String(text[text.index(after: text.startIndex)..<end])
            let rest = String(text[text.index(after: end)...])
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else {
                    throw ClientConnectError(message: "']' 之后只能是 ':port'")
                }
                portText = String(rest.dropFirst())
            }
        } else if text.filter({ $0 == ":" }).count == 1 {
            let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            host = String(parts[0])
            portText = String(parts[1])
        } else if text.contains(":") {
            throw ClientConnectError(message: "IPv6 目标必须加方括号(写法: [::1]:25565)")
        }

        guard !host.isEmpty else {
            throw ClientConnectError(message: "目标缺少主机名(写法: host[:port])")
        }

        var port = defaultPort
        if let portText {
            // 只接受 ASCII 数字（非 ASCII 数字（如阿拉伯-印度数字）不受支持，避免与其它实现分叉）。
            guard !portText.isEmpty, portText.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else {
                throw ClientConnectError(message: "端口必须是整数: \(portText)")
            }
            port = Int(portText) ?? -1
            guard (1...65535).contains(port) else {
                throw ClientConnectError(message: "端口越界(1-65535): \(portText)")
            }
        }
        return ClientConnectTarget(requested: text, host: host, port: port)
    }

    // MARK: - 参数族

    /// 选定参数族 → `(mode, reason)`；`override` 非 `auto` 时原样采用（`reason = forced`）。
    public static func resolveMode(version: String?, override: String = "auto") throws -> (mode: String, reason: String) {
        guard modes.contains(override) else {
            throw ClientConnectError(message: "未知的直连参数族: \(override)(可选 \(modes.joined(separator: "|")))")
        }
        if override != "auto" { return (override, "forced") }
        guard let numbers = versionNumbers(version) else {
            // 快照式 id（如 23w14a）：按现代版处理并提示，可用 --connect-mode 覆盖。
            return ("quick-play", "unknown-version")
        }
        return isModern(numbers) ? ("quick-play", "version>=1.20") : ("legacy", "version<=1.19")
    }

    /// 需要写到 stderr 的提示（B11 不静默）；无提示时为空数组。
    public static func notices(mode: String, reason: String, version: String?) -> [String] {
        switch reason {
        case "unknown-version":
            let id = version ?? "nil"
            return [
                "无法从版本 id \"\(id)\" 判定直连参数族,已按 quick-play 处理;"
                    + "若客户端停在主菜单,用 --connect-mode legacy 重试"
            ]
        case "forced":
            // 覆盖时按用户要求执行，但选错族会静默不生效 —— 必须说清楚。
            let numbers = versionNumbers(version)
            let modern = numbers.map(isModern) ?? true
            if mode == "legacy", modern {
                return ["版本 \(version ?? "") 不支持 --server/--port(1.20 起已移除),连接会被静默忽略"]
            }
            if mode == "quick-play", !modern {
                return ["版本 \(version ?? "") 不支持 quick play,连接会被静默忽略;用 --connect-mode legacy"]
            }
            return []
        default:
            return []
        }
    }

    // MARK: - 参数拼装

    /// 把目标拼成游戏参数（追加到 game 参数末尾）。
    public static func args(for target: ClientConnectTarget, mode: String) throws -> [String] {
        switch mode {
        case "quick-play":
            return ["--quickPlayMultiplayer", target.address]
        case "legacy":
            guard !target.host.contains(":") else {
                // 旧版把 host 当字符串交给 ServerAddress，裸 IPv6 未验证 → 明确不支持而不是静默失败。
                throw ClientConnectError(
                    code: "E_UNSUPPORTED",
                    message: "legacy 模式不支持 IPv6 目标(用 --connect-mode quick-play)"
                )
            }
            return ["--server", target.host, "--port", String(target.port)]
        default:
            throw ClientConnectError(message: "未知的直连参数族: \(mode)(可选 \(modes.joined(separator: "|")))")
        }
    }

    /// 一次性解析 → `(plan, args)`；CLI / 一致性适配器都走这一条路径（错误在更早阶段暴露）。
    public static func resolve(
        requested: String,
        version: String?,
        modeOverride: String = "auto"
    ) throws -> ClientConnectResolved {
        let target = try parseTarget(requested)
        let (mode, reason) = try resolveMode(version: version, override: modeOverride)
        let args = try args(for: target, mode: mode)
        let plan = ClientConnectPlan(
            requested: requested,
            mode: mode,
            reason: reason,
            host: target.host,
            port: target.port,
            address: target.address
        )
        return ClientConnectResolved(plan: plan, args: args)
    }

    // MARK: - internals

    /// 取版本 id 的前两段数字（与 Python `re.search(r"(\d+)\.(\d+)")` 同语义）。
    static func versionNumbers(_ version: String?) -> (major: Int, minor: Int)? {
        guard let version, !version.isEmpty else { return nil }
        guard let regex = try? NSRegularExpression(pattern: "(\\d+)\\.(\\d+)") else { return nil }
        let full = NSRange(version.startIndex..., in: version)
        guard let match = regex.firstMatch(in: version, range: full),
              let majorRange = Range(match.range(at: 1), in: version),
              let minorRange = Range(match.range(at: 2), in: version),
              let major = Int(version[majorRange]),
              let minor = Int(version[minorRange])
        else { return nil }
        return (major, minor)
    }

    static func isModern(_ numbers: (major: Int, minor: Int)) -> Bool {
        numbers.major >= 2 || (numbers.major == quickPlaySince.major && numbers.minor >= quickPlaySince.minor)
    }
}
