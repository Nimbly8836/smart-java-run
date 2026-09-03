# Single-Instance Daemon And Debounced Watch Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Prevent duplicate `sjr` daemon app/watcher processes and batch watch-triggered compiles until files have been quiet for 10 seconds.

**Architecture:** Extend config and managers with single-instance state checks, add watch-path validation, and evolve `SJR::Watcher` from immediate compile-on-change to debounced burst handling with one deferred follow-up compile.

**Tech Stack:** Ruby, Minitest, TOML via `toml-rb`, no new runtime dependencies.

---

## File Structure

- Modify `lib/sjr/config.rb`: parse `watch.debounce`.
- Modify `lib/sjr/cli.rb`: add single-instance start refusal, watch-path validation, debounce wiring, and clearer startup errors.
- Modify `lib/sjr/process_manager.rb`: expose duplicate-start safety for app daemons.
- Modify `lib/sjr/watch_manager.rb`: expose duplicate-start safety and watcher process matching/status.
- Modify `lib/sjr/watcher.rb`: implement debounce and one-follow-up compile semantics.
- Modify `README.md`: document `debounce`, duplicate-start behavior, and dangerous-path rejection.
- Modify tests under `test/sjr/*`.

---

### Task 1: Add failing tests for config and manager single-instance behavior

**Files:**
- Modify: `test/sjr/config_test.rb`
- Modify: `test/sjr/process_manager_test.rb`
- Modify: `test/sjr/watch_manager_test.rb`

- [ ] Write failing tests for `watch.debounce` default/parsing.
- [ ] Write failing tests showing app `start_daemon` refuses when already running.
- [ ] Write failing tests showing watcher `start_daemon` refuses when already running.
- [ ] Run targeted tests and confirm they fail for the expected reasons.

### Task 2: Implement config and manager protections

**Files:**
- Modify: `lib/sjr/config.rb`
- Modify: `lib/sjr/process_manager.rb`
- Modify: `lib/sjr/watch_manager.rb`

- [ ] Add `watch_debounce` parsing with default `10.0`.
- [ ] Add status/running checks to watcher manager similar to app manager.
- [ ] Refuse duplicate daemon starts while allowing stale pid recovery.
- [ ] Run targeted tests and confirm they pass.

### Task 3: Add failing CLI tests for duplicate-start refusal and path validation

**Files:**
- Modify: `test/sjr/cli_test.rb`

- [ ] Write failing tests for app duplicate daemon start refusal.
- [ ] Write failing tests for watcher duplicate daemon start refusal.
- [ ] Write failing tests for rejecting dangerous watch paths like `target/classes`.
- [ ] Run targeted CLI tests and confirm they fail for the expected reasons.

### Task 4: Implement CLI start guards and watch validation

**Files:**
- Modify: `lib/sjr/cli.rb`

- [ ] Add helper checks before daemon app start.
- [ ] Add helper checks before daemon watcher start.
- [ ] Validate watch paths before foreground/daemon watcher startup.
- [ ] Thread `watch_debounce` through internal/foreground watcher creation.
- [ ] Run targeted CLI tests and confirm they pass.

### Task 5: Add failing watcher debounce tests

**Files:**
- Modify: `test/sjr/watcher_test.rb`

- [ ] Write failing tests that a burst of changes compiles once after the quiet window.
- [ ] Write failing tests that changes during compile schedule one follow-up compile.
- [ ] Run watcher tests and confirm they fail for the expected reasons.

### Task 6: Implement debounce watcher behavior

**Files:**
- Modify: `lib/sjr/watcher.rb`

- [ ] Replace immediate compile-on-change with dirty + quiet-window tracking.
- [ ] Keep current polling loop but use `debounce` instead of compiling immediately.
- [ ] Record changes seen during compile and run one follow-up compile afterward.
- [ ] Run watcher tests and confirm they pass.

### Task 7: Documentation and verification

**Files:**
- Modify: `README.md`

- [ ] Document `debounce = 10.0` and burst-compilation semantics.
- [ ] Document duplicate-start refusal and dangerous watch-path rejection.
- [ ] Run the full test suite.
- [ ] Check working tree state.
