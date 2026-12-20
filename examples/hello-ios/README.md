# hello-ios

A pure Faber note-store and lifecycle package (`src/models.fab`, `src/store.fab`, `src/lifecycle.fab`, `src/main.fab`) that serves as the core for the iOS reference app. Host bindings and the SwiftUI shell are added in follow-up PRs.

## Record Format

- **Valid empty document:** `""` (0 bytes).
- **Non-empty document:** header line `v1`, followed by `\n`-separated rows (at most one trailing `\n` is accepted on decode).
- **Row shape:** `<id>\t<escaped_title>\t<escaped_body>` where `<id>` is a canonical non-negative ASCII integer (unique within the document) and field escapes are strictly `\\`, `\n`, `\r`, and `\t`.
- **Whole-document validation:** any malformed row, unknown escape, stray control character, blank line, bad header, or duplicate ID rejects the entire document and enters the protected `error` load state.

## Load & Write Rules

- **`"missing"` (confirmed absence):** seeds the default note in the `seeded` state and requests an initial write.
- **`"ok"` with valid empty or non-empty text:** enters `loaded` without seeding and never requests a write.
- **`"error"`, unknown status, or malformed payload:** enters the protected `error` state; edits, write acknowledgements, and background flush events cannot replace the source.
- **Dirty tracking & retries:** real edits bump `revision` and mark the store dirty; no-op edits stay clean. Successful writes clear `dirty` only when acknowledging the latest revision; failed writes preserve `dirty` and retry with the same payload.

## Scene Phase, Timer Ownership & Stale Ticks

- **Real initial phase:** `start_app` and `transition_phase` accept `"active"`, `"inactive"`, or `"background"` (unknown tokens stay unset with no actions). Only `"active"` starts the heartbeat timer; no synthetic active phase or premature tick is emitted.
- **Generation-tagged timers:** each activation allocates a unique `heartbeat-<generation>` timer name matching the payload carried by `FaberAppleTimerRegistry`. Transitions derive `start_timer`, `stop_timer`, and `flush_save` actions while keeping `timer_running` consistent, and duplicate phase events emit no duplicate actions.
- **Stale tick rejection & purity:** `receive_tick` accepts a tick only while `active` with `timer_running == true` and an exact match on `active_timer_name`. Wrong-name, paused, and late ticks from earlier activations are rejected, and accepted ticks never dirty the note store.
- **Background flush:** transitioning into `background` (including after `inactive`) delegates `flush_save` to `background_save_intent` so clean, unloaded, and protected error stores never emit writes.

## Fast Loop

```bash
# Type-check and run co-located tests (primary fast loop)
faber check examples/hello-ios && faber test examples/hello-ios

# Emit a Swift 6 library file outside Git (keep generated output untracked)
faber emit --package -t swift --library examples/hello-ios -o /tmp/GeneratedHelloIOS.swift
```

Generated Swift files such as `host/Generated*.swift` are ignored by `.gitignore`.
