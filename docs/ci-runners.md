# CI macOS Runner 策略（OrzMCKit）

> **状态**：现行｜**最后更新**：2026-12-30
> 适用范围：`.github/workflows/ci.yml`、`.github/workflows/release.yml`。

## 1. 结论

- **日常 PR / push 的 5 个 macOS job（`test` / `platform` / `ledger` / `cli-acceptance` / `conformance`）
  固定到 `macos-15-intel`**（标准 Intel 池，独立于紧缺的 arm64 池，避开 `macos-26-intel` 当前已知
  偶发挂死）。
- **主架构原生验证保留**：`ci.yml` 增加每日 19:23 UTC `schedule`，同一套 macOS job 在
  `macos-26`（arm64）上完整重跑；`platform` 在 arm64 上继续验证「声明 macOS 13 下限 +
  arm64 native minos + arm64→x86_64 交叉编译 + Intel artifact」。
- **`release.yml`**：默认 `macos-15`（arm64）/ `macos-15-intel`（x86_64），新增 `workflow_dispatch`
  覆盖输入 `runner_arm64`（可选 `macos-15`/`macos-26`）与 `runner_x86_64`
  （可选 `macos-15-intel`/`macos-26-intel`），默认值不变以保证发布产物来源一致。
- **Windows job 不随夜间 schedule 跑**：仍只在 main push / 手动触发执行。
- 所有 job 名称保持不变；未改 required check。

## 2. 证据与工具链

- 官方容量问题：`actions/runner-images#15291`（arm64 macOS hosted 容量不足，15 分钟未分配自动取消，
  `timeout-minutes` 不延长排队）；`actions/runner#4833`。
- `macos-26-intel` 挂死：`actions/runner-images#15596`（本组织在 `OrzMCApp#186` 实测复现：iOS
  Simulator 构建超过 45 分钟上限、55 分钟才结束、cancel 确认延迟）。
- 本仓库 macOS 平台下限 **13.0**、Universal `arm64 + x86_64`；Xcode/Swift 6.0 工具链；
  `macos-15-intel` 镜像预装 Xcode 26.3，且 `macos-15-intel` 在 issue 报告的 2446 个 job 中
  0 挂死；`macos-15` 系列 **2027-08-02 开始弃用、2027-11-29 停止支持**（`runner-images#15456`）。
- 缓存 key 已加 `runner.arch`：Intel PR 与 arm64 夜间回归不共享不兼容的 `.build` / SwiftPM 缓存。

## 3. 工作流 → Runner 对照

| 工作流 / job | 触发 | Runner | 理由 |
|---|---|---|---|
| `ci.yml` → `test` / `ledger` / `cli-acceptance` / `conformance` | PR / push / schedule / dispatch | 日常 `macos-15-intel`；schedule `macos-26` | 独立 Intel 池不排队；夜间保留 arm64 原生完整回归 |
| `ci.yml` → `platform` | 同上 | 日常 `macos-15-intel`；schedule `macos-26` | 日常验 minos ≤13 + x86_64 产物；夜间额外验 arm64 交叉编译 |
| `ci.yml` → `portability` / `linux` | PR / push / schedule / dispatch | `ubuntu-latest`（不变） | 跨平台静态检查与 Linux 构建 |
| `ci.yml` → `windows` / `windows-arm64` | push main / dispatch（arm64 仅 dispatch） | `windows-2022` / `windows-11-arm`（不变） | 不随 schedule 增加成本 |
| `release.yml` → `build`（macOS） | tag `v*` / dispatch | 默认 `macos-15`（arm64）+ `macos-15-intel`（x86_64）；可用输入覆盖 | 发布默认保持已验证组合，容量应急可手动切换 |

## 4. 验证与回退

- PR 上在 `macos-15-intel` 实跑完整 CI；记录拿机等待、耗时与各 job 结果在 PR 描述/HANDOFF。
- 手动 `workflow_dispatch`（`runner=macos-26`）验证夜间/主架构路径。
- **回退**：手动触发时把 `runner` 填 `macos-26`；整体回退则把 `ci.yml` 的 `runs-on` 表达式改回
  `macos-15` 并移除 `schedule`（或只保留 `macos-26` 夜间回归），提交 revert PR；不改 job 名、
  不改分支保护、不影响密钥与产物格式。
- 复核触发点：2027 年进入 `macos-15` 弃用倒计时前，或 `runner-images#15596` 修复后，评估切到
  `macos-26-intel`。
