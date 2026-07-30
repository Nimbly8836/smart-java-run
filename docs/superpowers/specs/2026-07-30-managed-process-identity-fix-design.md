# Managed Process Identity and Stale PID Recovery

## 中文审查摘要

本设计修复多模块项目中 SJR 因自动探测到不同 JAR 而错误覆盖受管进程状态的问题。核心方案是：只要 PID 状态存在，就优先以相邻的 `app.pid.jar` 作为进程身份；当前自动探测结果仅用于兼容没有 sidecar 文件的旧状态或记录新启动进程。对于已经退出的 PID，`stop` 将清理 stale 状态并返回“未停止任何运行进程”；对于仍存活但身份不匹配的 PID，仍拒绝发送信号，避免 PID 复用造成误杀。

影响范围限于 `SJR::ProcessManager` 及其测试，不增加全局 Java 进程扫描。当前已丢失管理状态的遗留进程将作为一次性操作，在再次核对命令行后单独停止。

主要风险是错误区分 stale PID、PID 复用和暂时无法检查命令行的活动进程。设计通过验证 PID 必须为正整数，并将进程状态区分为 dead、matching、mismatched 和 unverifiable 来避免误发进程组信号或覆盖仍可能有效的状态。待确认的关键行为是：对已退出或 PID 文件非法的状态执行 `stop` 时自动删除状态文件并返回 `false`；对存活但无法验证身份的进程则保留状态并拒绝启动或停止。

## Context and Root Cause

SJR stores the daemon PID in `.sjr/app.pid` and the associated runnable JAR path in `.sjr/app.pid.jar`. In a multi-module Maven project, automatic JAR discovery may select a different runnable module after a later build or filesystem change.

The current `ProcessManager` gives the newly detected `@jar` precedence over the JAR recorded next to an existing PID. This makes a legitimately managed process appear stale when the detector selects another module. Startup then removes the original state and launches a second process, losing the ability to stop the first process safely.

The observed failure followed this sequence:

1. An existing managed `ruoyi-admin.jar` process remained alive.
2. Automatic detection later selected `zxkj-admin.jar`.
3. SJR compared the existing PID against `zxkj-admin.jar`, classified the state as stale, and replaced the state files.
4. The new `zxkj-admin.jar` process failed because port 8080 was already occupied by the original process.
5. `sjr stop` subsequently read the failed process PID and emitted `does not appear to be ...`, while the original process was no longer represented by SJR state.

## Goals

- Preserve the identity of an existing managed process across changes in automatic JAR detection.
- Prevent duplicate application daemons caused by overwriting valid state.
- Make `stop` clean up state for a PID that has already exited.
- Preserve the refusal to signal a live process whose command line does not match the recorded managed JAR.
- Maintain backward compatibility with PID files created before the JAR sidecar was introduced.
- Reject zero and negative PID values before invoking any process API.
- Preserve state and refuse destructive action when a live process cannot be inspected reliably.

## Non-Goals

- Scanning all Java processes to reconstruct lost SJR state.
- Stopping every process whose command line contains a similar JAR name.
- Changing JAR discovery ordering.
- Refactoring watcher process management.
- Automatically choosing which independently running application should own a shared port.

## Design

### Recorded Identity Precedence

When a PID file exists, the adjacent JAR sidecar is the authoritative identity of that managed process. `ProcessManager` will therefore resolve an **existing-state identity** in this order:

1. A non-empty JAR path read from `.sjr/app.pid.jar`.
2. The currently supplied `@jar`, used as a compatibility fallback for legacy state without a sidecar.

This ordering applies to `running?`, `status`, duplicate-start protection, and `stop`.

A **new-start identity** is computed independently after spawning:

1. The JAR parsed from the actual command argument following `-jar`.
2. The currently supplied `@jar` only if the command does not expose a JAR argument.

A previous sidecar must never participate in new-start identity selection. The command is authoritative when it disagrees with `@jar`, because it represents what was actually passed to Java.

**中文提示：** sidecar 表示“已有 PID 启动时对应哪个 JAR”，自动探测表示“现在可能选择哪个 JAR”，而实际启动命令表示“这次真正启动了哪个 JAR”。三者不能共用同一优先级。

### PID Validation and Process-State Classification

A valid recorded PID is a base-10 integer greater than zero. Empty, malformed, zero, and negative values are invalid and must never reach `alive?`, `command_line`, or `kill`. Invalid state is cleaned in the same way as a dead PID.

For a positive PID, `ProcessManager` distinguishes four internal conditions:

- **dead**: the PID is not alive;
- **matching**: the PID is alive and its command line contains the existing-state JAR;
- **mismatched**: the PID is alive, its non-empty command line was read successfully, and it does not contain the existing-state JAR;
- **unverifiable**: the PID is alive, but no expected JAR is available or the command line is empty, unreadable, or raises an inspection error.

Path containment protects against mismatched-process PID reuse. It cannot distinguish a new process that happens to run the exact same JAR path; stronger protection would require a persisted process birth-time token and is outside this fix.

### Stop Behavior

`stop` applies the classification as follows:

1. If no valid PID is recorded, remove any remaining PID and JAR sidecar state and return `false`.
2. If the PID is dead, remove both state files and return `false`.
3. If the PID is mismatched or unverifiable, raise `UnsafeProcess` without sending a signal or deleting state.
4. If the PID is matching, preserve the existing TERM, wait, optional KILL, and cleanup flow.

This separation avoids presenting normal stale state as an unsafe live-process mismatch while retaining protection against verifiably different processes and uncertain inspection results.

### Startup Behavior

`start_daemon` evaluates the existing process state before spawning. With recorded identity precedence, an existing matching process remains `running` even if current JAR detection selects another module. Startup therefore raises `AlreadyRunning` and does not overwrite its state.

A dead or positively mismatched PID is `stale`; startup may clear SJR's stale state and launch a new managed daemon. It must never signal the mismatched process during cleanup. An unverifiable live PID has status `unknown`; startup raises `UnsafeProcess`, preserves both state files, and does not spawn. This conservative result may surface through status reporting as `unknown` rather than pretending that the process is definitely running or stale.

### Operational Follow-Up (Outside Code Scope)

The already orphaned `ruoyi-admin.jar` process cannot be recovered reliably from the overwritten SJR state. This environment-specific cleanup is not part of the implementation and will be handled as an explicit one-time operation after verification:

1. Re-read the target PID and full command line.
2. Confirm that the process is still the expected `ruoyi-admin.jar` instance.
3. Send `TERM` only to that verified PID.
4. Verify that it exits; do not use broad `pkill` matching.
5. Remove the current stale SJR state through normal `sjr stop` behavior or targeted state cleanup if necessary.

## Error Handling and Safety

- A dead or invalid PID is treated as stale state, not as an unsafe process.
- PID values less than or equal to zero never reach Ruby process APIs, preventing process-group signaling.
- A live mismatched or unverifiable PID remains protected from termination.
- Unverifiable live state also blocks startup and is preserved for diagnosis.
- Missing JAR sidecars retain compatibility through the current JAR fallback.
- New state records the JAR from the actual `-jar` command before falling back to `@jar`.
- No process discovery heuristic is added; SJR stops only a PID explicitly represented by its state.
- State files are removed together to avoid retaining a JAR identity without its PID.

## Testing Strategy

Add focused `ProcessManager` regression tests before changing production code:

1. An existing PID matching the recorded sidecar JAR is considered running even when the currently detected JAR differs.
2. Duplicate startup is refused in that scenario and does not spawn or overwrite state.
3. `stop` targets the recorded sidecar JAR rather than the newly detected JAR.
4. `stop` removes PID and sidecar files and returns `false` when the PID is dead.
5. Empty, malformed, zero, and negative PID values are cleaned without calling any process-helper method.
6. A live PID with a readable command line that does not match the recorded JAR still raises `UnsafeProcess` on stop and receives no signal.
7. A live PID with an empty command line or an inspection error is `unknown`, preserves state, refuses startup, and receives no signal.
8. Legacy state without a sidecar still falls back to the currently supplied JAR.
9. A new start replaces an old sidecar with the JAR parsed from its actual command.
10. When `@jar` and the command's `-jar` argument differ, the command JAR is recorded.

Run the focused process-manager tests first, then the complete test suite. Operational cleanup of the orphan process occurs only after automated verification succeeds.

## Compatibility

The constructor and command APIs of `ProcessManager` remain unchanged. Existing callers continue supplying `jar:` as before. `status` may now return `unknown` for an alive PID whose identity cannot be inspected safely. State created by older SJR versions remains usable when the currently detected or configured JAR still identifies the process.

## Technical Vocabulary / 技术词汇

- **authoritative identity** — 权威身份来源
- **sidecar file** — 与主状态文件并列保存附加信息的伴随文件
- **stale PID** — 指向已退出或不再属于原进程的过期 PID
- **PID reuse** — 操作系统将已释放 PID 分配给新进程
- **backward compatibility** — 向后兼容性
- **compatibility fallback** — 为兼容旧状态使用的后备逻辑
- **command-line identity validation** — 通过进程命令行验证身份
- **duplicate-start protection** — 防止重复启动的保护机制
- **orphan cleanup** — 对丢失管理状态的遗留进程进行清理
- **broad process matching** — 范围过宽、可能误杀的进程匹配

## 审查清单

- [ ] 是否同意已有 PID 必须优先使用 `app.pid.jar`，而不是当前自动探测结果？
- [ ] 是否同意 dead 或非法 PID 的 `stop` 行为是清理状态并返回 `false`？
- [ ] 是否确认 live-but-mismatched PID 必须继续拒绝停止？
- [ ] 是否同意无法读取活动进程命令行时返回 `unknown`、保留状态并拒绝启动/停止？
- [ ] 是否确认新启动记录以实际命令中的 `-jar` 参数为准？
- [ ] 是否确认本次不增加全局 Java 进程扫描或自动恢复？
- [ ] 是否同意仅在测试通过并再次核对命令行后停止当前遗留进程？
