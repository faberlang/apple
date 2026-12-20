# Web Auth Device Fixture (`apple:ios/web_auth/*`)

Focused, opt-in iOS 18+ app fixture for exercising `ASWebAuthenticationSession` via `FaberAppleWebAuth` on a signed physical device with a controlled redirect, cancellation, and retry.

CI never signs or executes this fixture on hardware; signed-device execution is intentionally opt-in.

## Evidence Categories

Keep these three categories strictly separate when recording verification results:

| Category | What it proves | Status |
| --- | --- | --- |
| **Fake / unit tests** (`Tests/FaberAppleTests/FaberAppleWebAuthTests.swift`) | Coordinator ownership, single terminal callback, refusal to start, missing anchor, duplicate ID, unexpected return URL, user cancel, app cancel, late completion after cancel, concurrent requests, restart, scene disconnect, weak reference release, diagnostic sanitization | Verified via `swift test` and `xcodebuild test` (iOS Simulator) |
| **iOS Simulator** | Swift 6 compilation against `AuthenticationServices`, `SystemWebAuthSessionFactory` creation/cancel/release, `FaberApplePresentation` integration, `FaberAppleEvents` main-actor delivery | Verified via `xcodebuild test` and `WebAuthProbe` Simulator build |
| **Signed physical device** | Real Safari View Service / `ASWebAuthenticationSession` presentation, controlled HTTPS redirect back to custom scheme or HTTPS callback, user cancel, explicit app cancel, and retry on hardware | **Opt-in / not yet executed in CI** |

## Controlled Redirect Endpoint

Use a test-only HTTPS endpoint that you control (never production credentials or real tokens) which redirects to your configured callback destination:

```text
HTTP/1.1 302 Found
Location: faber-web-auth-probe://callback?code=probe-ok&state=probe-state
```

`WebAuthProbe` displays only a redacted callback summary (`<scheme>://<host><path>?<redacted>`) in its sanitized state panel and clipboard export so query parameters are never copied into verification logs.

## Opt-In Signed-Device Runbook

Prerequisites:
- Xcode with iOS 18+ SDK and `xcodegen`
- A physical iPhone/iPad connected and trusted for development
- Your own Apple Developer Team ID (`DEVELOPMENT_TEAM`)

```bash
cd Tests/WebAuthDeviceFixture
xcodegen generate

# Build and sign for a physical device (opt-in; supply your own team ID and device UDID)
xcodebuild build \
  -project WebAuthProbe.xcodeproj \
  -scheme WebAuthProbe \
  -destination "platform=iOS,id=<DEVICE_UDID>" \
  DEVELOPMENT_TEAM="<TEAM_ID>" \
  PRODUCT_BUNDLE_IDENTIFIER="<YOUR_BUNDLE_ID>" \
  -allowProvisioningUpdates
```

Install with `xcrun devicectl device install app --device <DEVICE_UDID> <path-to-WebAuthProbe.app>` and verify all three scenarios:

1. **Controlled redirect (completion):** Enter your controlled `https://` redirect URL and `faber-web-auth-probe://callback`, tap **Start Auth Session**, complete the redirect, and confirm `start=accepted`, `outcome=completed`, `reason=none`, `callback=faber-web-auth-probe://callback?<redacted>`, and `events=1`.
2. **Cancellation:** Start again, then either tap **Cancel** in the system sheet (`outcome=cancelled`, `reason=user_cancelled`) or trigger **Cancel Active Session** (`cancel=cancelled`, `outcome=cancelled`, `reason=app_cancelled`). Confirm `events` increments by exactly `1` and `callback=none`.
3. **Retry:** Tap **Retry Auth Session** after completion or cancellation and confirm a fresh request ID starts (`start=accepted`), completes normally, and increments `events` by exactly `1`.

## Sanitized Hardware Evidence Template

Record completed hardware runs separately below (never paste query tokens, authorization codes, device UDIDs, team IDs, or personal paths):

```text
Date: <YYYY-MM-DD>
Device class / iOS version: <e.g. iPhone (iOS 18.x)>
Callback destination type: <custom scheme | https>
Ephemeral session: <true | false>
Scenario 1 (controlled redirect): <pass/fail> — start=..., outcome=..., reason=..., events=...
Scenario 2 (user cancel): <pass/fail> — outcome=..., reason=..., events=...
Scenario 3 (app cancel): <pass/fail> — cancel=..., outcome=..., reason=..., events=...
Scenario 4 (retry): <pass/fail> — start=..., outcome=..., reason=..., events=...
```
