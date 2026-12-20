# hello-ios

A pure Faber note-store package (`src/models.fab`, `src/store.fab`, `src/main.fab`) that serves as the core for the iOS reference app. Host bindings, lifecycle/timer state, and the SwiftUI shell are added in follow-up PRs.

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

## Fast Loop

```bash
# Type-check and run co-located tests (primary fast loop)
faber check examples/hello-ios && faber test examples/hello-ios

# Emit a Swift 6 library file outside Git (keep generated output untracked)
faber emit --package -t swift --library examples/hello-ios -o /tmp/GeneratedHelloIOS.swift
```

Generated Swift files such as `host/Generated*.swift` are ignored by `.gitignore`.
