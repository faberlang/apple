# iOS Device Deployment (Explicit Signing, Provisioning, and `devicectl`)

This guide covers moving a generated [`faberlang/apple`](https://github.com/faberlang/apple) iOS app from the **default unsigned Simulator build** to an **explicitly signed physical-device build, install, and launch** using `xcodebuild` and `xcrun devicectl`.

> **Scope:** TestFlight uploads, `xcodebuild -exportArchive`, App Store Connect distribution automation, and automated CI signing or device deployment are intentionally **out of scope**.

> **Command review vs. real device run:** Every command, subcommand, and flag in this guide was reviewed against the installed `xcodebuild` (`Xcode 27.3`, build `27C47`) and `xcrun devicectl` (`699.4`) CLI help output. A CLI help review confirms command syntax and available options only — it does **not** prove signing credentials, Apple Developer portal provisioning, or a real physical-device install and launch. Verify physical-device steps interactively on a paired, unlocked, trusted device when you need hardware sign-off.

---

## Placeholders Used in This Guide

Never commit real Apple Team IDs, device UDIDs, provisioning profiles, certificates, or App Store Connect API keys to source control. Replace these placeholders locally in your shell:

| Placeholder | Example value | Where it comes from |
| --- | --- | --- |
| `<SCHEME>` | `PulseMinimal` | Generated Swift target / Xcode scheme (`host/project.yml` → `name` / `schemes`) |
| `<BUNDLE_ID>` | `com.example.pulse-minimal` | Generated `PRODUCT_BUNDLE_IDENTIFIER` (override with a unique ID owned by your team if needed) |
| `<APPLE_TEAM_ID>` | `TEAMID1234` | Your Apple Developer Team ID (placeholder only; do not commit) |
| `<DEVICE_ID>` | `00008101-0000000000000000` | Explicit device identifier from `xcrun devicectl list devices` (UDID, ECID, serial number, CoreDevice UUID, name, or DNS name) |
| `<CONFIGURATION>` | `Debug` | `Debug` or `Release` |
| `<DERIVED_DATA>` | `./DerivedData` | Explicit `-derivedDataPath` passed to `xcodebuild` |
| `<PROFILE_NAME>` | `My App Dev Profile` | Manual signing only: provisioning profile name or UUID |

---

## 1. Default Unsigned Workflows (No Signing, No Provisioning, No Device)

Generated apps always default to **unsigned** builds. Running `./scripta/build` never reads signing identities, never requests provisioning updates, never accesses the Apple Developer portal, and never invokes `xcrun devicectl`:

```bash
# Default: check, test, emit host/GeneratedFaber.swift, run xcodegen, and build unsigned for Simulator
./scripta/build --target simulator

# Unsigned generic iPhoneOS device bundle (compile/link check only; not installable on hardware)
./scripta/build --target device

# Both unsigned Simulator and generic iPhoneOS bundles
./scripta/build --target all
```

Under the hood, `./scripta/build` passes:

```text
CODE_SIGNING_ALLOWED=NO
CODE_SIGNING_REQUIRED=NO
CODE_SIGN_IDENTITY=""
```

with **no** `DEVELOPMENT_TEAM`, **no** `CODE_SIGN_STYLE`, **no** `-allowProvisioningUpdates`, and **no** `-allowProvisioningDeviceRegistration`.

Likewise, the generated `host/project.yml` omits all signing settings (`DEVELOPMENT_TEAM`, `CODE_SIGN_STYLE`, `CODE_SIGN_IDENTITY`, `PROVISIONING_PROFILE_SPECIFIER`), and repository CI (`.github/workflows/ci.yml`) runs strictly unsigned builds and Simulator tests with zero signing credentials or physical device actions.

For automated, isolated Simulator verification of a freshly generated app completely outside the `faberlang/apple` checkout (including a Faber-only edit and rebuild), use [`scripta/verify-external-ios-app`](../scripta/verify-external-ios-app) as documented in [README.md — Full iOS Simulator Round Trip (and CI)](../README.md#3-full-ios-simulator-round-trip-and-ci).

---

## 2. Trust Boundary: What Requires a Trusted Device?

Each step below requires progressively more explicit opt-in and local setup:

| Step | Requires Apple Developer team / signing? | Contacts Apple Developer portal? | Requires paired, unlocked, trusted physical device? | Run in CI? |
| --- | --- | --- | --- | --- |
| `./scripta/build --target simulator` | No | No | No | Yes |
| `./scripta/build --target device` (generic unsigned) | No | No | No | Yes |
| `scripta/verify-external-ios-app` (Simulator) | No | No | No | Yes |
| `xcrun devicectl list devices` | No | No | No (lists known devices) | No |
| `xcrun devicectl manage pair` & Developer Mode | No | No | **Yes** (user taps Trust / enables Developer Mode) | No |
| Signed `xcodebuild` (local profile already present) | **Yes** | No | No (if using `generic/platform=iOS` and existing profile) | No |
| Signed `xcodebuild` with `-allowProvisioningUpdates` | **Yes** | **Yes** | No (unless also adding `-allowProvisioningDeviceRegistration`) | No |
| `xcrun devicectl device install app` | **Yes** (signed `.app`) | No | **Yes** (paired, unlocked, Developer Mode on) | No |
| `xcrun devicectl device process launch` | **Yes** (trusted cert on device) | No | **Yes** (paired, unlocked, Developer Mode on, cert trusted) | No |
| Physical capability checks (Keychain, AASA, haptics, auth, biometrics) | **Yes** | Depends on capability | **Yes** | No |

---

## 3. Discover and Explicitly Select a Physical Device

Always discover devices explicitly and bind one identifier to `DEVICE_ID`. Never write scripts that blindly target "the first connected device."

```bash
# Human-readable table (output layout is not guaranteed stable across Xcode releases)
xcrun devicectl list devices

# Versioned JSON output for inspection or automation (pass '-' for stdout or a file path)
xcrun devicectl list devices --json-output - --omit-deprecated-fields-in-json
```

Useful discovery filters verified against `xcrun devicectl list devices --help`:

```bash
# Case-insensitive substring match across columns
xcrun devicectl list devices --search iPhone

# NSPredicate filter (table column titles or dotted JSON field paths)
xcrun devicectl list devices --filter "Name CONTAINS 'iPhone'"

# Also display the CoreDevice ID column alongside the default Identifier column
xcrun devicectl list devices --columns "CoreDevice ID"
```

In JSON output, prefer `identifier` and the `properties` dictionary (legacy `hardwareProperties`, `deviceProperties`, and `connectionProperties` keys are deprecated and omitted by `--omit-deprecated-fields-in-json`).

Select one device explicitly:

```bash
SCHEME="<SCHEME>"
BUNDLE_ID="<BUNDLE_ID>"
APPLE_TEAM_ID="<APPLE_TEAM_ID>"
DEVICE_ID="<DEVICE_ID>"
CONFIGURATION="Debug"
DERIVED_DATA="./DerivedData"
```

If the device is visible but not yet paired, pair it explicitly (then unlock the device, tap **Trust** when prompted, and enable **Settings → Privacy & Security → Developer Mode** on iOS):

```bash
xcrun devicectl manage pair --device "$DEVICE_ID"
```

Check lock state, Developer Disk Image (DDI) services, and device details before building or installing:

```bash
xcrun devicectl device info lockState --device "$DEVICE_ID"
xcrun devicectl device info ddiServices --device "$DEVICE_ID"
xcrun devicectl device info details --device "$DEVICE_ID"
```

You can also confirm which destinations `xcodebuild` sees for the generated project:

```bash
xcodebuild -project "host/${SCHEME}.xcodeproj" -scheme "$SCHEME" -showdestinations
```

---

## 4. Prepare the Generated Project

From the root of your generated app, run the fast Faber loop, emit fresh Swift code, and generate the Xcode project:

```bash
faber check --package .
faber test --forbid-only .
faber emit --package -t swift --library . -o host/GeneratedFaber.swift
xcodegen generate --spec host/project.yml --project host
```

Keep `host/project.yml` free of personal signing defaults. Pass signing choices explicitly on the `xcodebuild` command line (or in a local, gitignored `.xcconfig` passed via `-xcconfig <path>`).

---

## 5. Build a Signed Physical-Device App (Explicit Opt-In)

Choose **automatic** or **manual** signing explicitly.

### Explicit Opt-In Warning for `-allowProvisioningUpdates`

Per `xcodebuild -help`:

- **`-allowProvisioningUpdates`** allows `xcodebuild` to communicate with the Apple Developer portal:
  - For **automatic** signing, it creates and updates provisioning profiles, App IDs, and certificates.
  - For **manual** signing, it downloads missing or updated provisioning profiles.
  - Requires either a developer account signed in via **Xcode → Settings → Accounts**, or explicit App Store Connect API key flags (`-authenticationKeyPath`, `-authenticationKeyID`, `-authenticationKeyIssuerID`). Never commit key files or print credentials in logs.
- **`-allowProvisioningDeviceRegistration`** allows `xcodebuild` to register the destination device on the Apple Developer portal if necessary. It **only takes effect when `-allowProvisioningUpdates` is also passed**.

Because these flags mutate developer portal state and require account credentials, they are **never defaulted** and **never enabled in CI**. Pass them only when you explicitly intend to update provisioning state.

### Option A: Automatic Signing (with Explicit Provisioning Update)

```bash
xcodebuild \
  -project "host/${SCHEME}.xcodeproj" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "platform=iOS,id=${DEVICE_ID}" \
  -derivedDataPath "$DERIVED_DATA" \
  "PRODUCT_BUNDLE_IDENTIFIER=${BUNDLE_ID}" \
  "DEVELOPMENT_TEAM=${APPLE_TEAM_ID}" \
  CODE_SIGN_STYLE=Automatic \
  -allowProvisioningUpdates \
  build
```

- Omit `-allowProvisioningUpdates` once valid local signing certificates and provisioning profiles are already installed and you do not want `xcodebuild` to contact Apple's portal.
- Add `-allowProvisioningDeviceRegistration` **only** if you explicitly want Xcode to register `$DEVICE_ID` on your developer team portal.
- To build without connecting the target device yet (using an already-registered profile), replace `-destination "platform=iOS,id=${DEVICE_ID}"` with `-destination "generic/platform=iOS"`.

### Option B: Manual Signing (No Portal Mutation)

```bash
xcodebuild \
  -project "host/${SCHEME}.xcodeproj" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "platform=iOS,id=${DEVICE_ID}" \
  -derivedDataPath "$DERIVED_DATA" \
  "PRODUCT_BUNDLE_IDENTIFIER=${BUNDLE_ID}" \
  "DEVELOPMENT_TEAM=${APPLE_TEAM_ID}" \
  CODE_SIGN_STYLE=Manual \
  "CODE_SIGN_IDENTITY=Apple Development" \
  "PROVISIONING_PROFILE_SPECIFIER=<PROFILE_NAME>" \
  build
```

### Exact `.app` Product Path

For a physical-device (`iphoneos`) build, `xcodebuild` writes the signed bundle to:

```bash
APP_PATH="${DERIVED_DATA}/Build/Products/${CONFIGURATION}-iphoneos/${SCHEME}.app"
test -d "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"
```

(By contrast, Simulator builds write to `${DERIVED_DATA}/Build/Products/${CONFIGURATION}-iphonesimulator/${SCHEME}.app` and cannot be installed on a physical device.)

---

## 6. Install, Launch, Inspect, and Uninstall via `xcrun devicectl`

Both install and launch require an explicit `--device "$DEVICE_ID"` flag.

### Install (Explicit)

```bash
xcrun devicectl device install app --device "$DEVICE_ID" "$APP_PATH"
```

To capture structured output (for example the `launchServicesIdentifier` returned by install for immediate launch synchronization), add `--json-output <path>`:

```bash
xcrun devicectl device install app \
  --device "$DEVICE_ID" \
  --json-output /tmp/devicectl-install.json \
  "$APP_PATH"
```

### Launch (Explicit)

```bash
xcrun devicectl device process launch --device "$DEVICE_ID" "$BUNDLE_ID"
```

Common verified options from `xcrun devicectl device process launch --help`:

- `--terminate-existing` — terminate any already-running instance before launching.
- `--console` — attach the app's standard streams to `devicectl` and wait for exit (note: `--json-output -` is rejected with `--console`; pass a file path instead).
- `--payload-url <url>` — pass a URL to open during launch.
- `--start-stopped` — launch suspended, waiting for LLDB attach.
- `--activate` / `--no-activate` — launch in the foreground (default: `--activate`) or background.
- `--launch-persistent-identifier <id>` — pass the `launchServicesIdentifier` returned by `device install app` to synchronize Launch Services state for a recently installed app.

### Inspect Installed Apps & Uninstall

```bash
# List developer apps installed on the device
xcrun devicectl device info apps --device "$DEVICE_ID"

# Remove the test app from the device
xcrun devicectl device uninstall app --device "$DEVICE_ID" "$BUNDLE_ID"
```

---

## 7. Common Pairing, Trust, Developer Mode, and Provisioning Failures

| Symptom | Likely cause | Remediation |
| --- | --- | --- |
| Device missing from `xcrun devicectl list devices` | Cable/network disconnected, device asleep, or never paired | Reconnect via USB (preferred for first-time setup), unlock the device, tap **Trust**, and rerun `xcrun devicectl list devices`. |
| Pairing error / device reports unpaired | Trust dialog dismissed or expired | Run `xcrun devicectl manage pair --device "$DEVICE_ID"` and confirm **Trust** on the unlocked device. |
| Launch/install fails while locked | Device passcode lock active | Check `xcrun devicectl device info lockState --device "$DEVICE_ID"`, unlock the device, and retry. |
| Developer Mode disabled / DDI unavailable | iOS Developer Mode is off or awaiting reboot | Enable **Settings → Privacy & Security → Developer Mode**, reboot, confirm the prompt, and verify with `xcrun devicectl device info ddiServices --device "$DEVICE_ID"`. |
| `Signing for "<SCHEME>" requires a development team` | Expected default — `host/project.yml` sets no signing defaults | Pass `DEVELOPMENT_TEAM=<APPLE_TEAM_ID>` and `CODE_SIGN_STYLE=Automatic` (or `Manual` + profile) on the `xcodebuild` invocation. |
| `No profiles for '<BUNDLE_ID>' were found` | No local provisioning profile matches the team, bundle ID, and device | Ensure Xcode Accounts (or `-authenticationKey*` flags) has access to `<APPLE_TEAM_ID>`, or explicitly opt into `-allowProvisioningUpdates` (or install the manual profile). |
| Bundle identifier already in use by another team | `<BUNDLE_ID>` is not unique to your Apple Developer account | Override `PRODUCT_BUNDLE_IDENTIFIER` with a reverse-DNS identifier owned by your team. |
| Device not included in provisioning profile | Physical device UDID is not registered on the portal/profile | Register the device in your Apple Developer portal (or opt into `-allowProvisioningUpdates -allowProvisioningDeviceRegistration` with automatic signing), then rebuild. |
| `Untrusted Developer` when launching on device | First-time launch of a development-signed app | On the device, open **Settings → General → VPN & Device Management**, select your developer profile, and trust it. |
| Entitlement / capability mismatch on install | Added capability (e.g., Keychain Sharing, Associated Domains) not in the signed profile | Inspect installed profiles with `xcrun devicectl device profile list --device "$DEVICE_ID"`, update entitlements/profile on the portal (or opt into `-allowProvisioningUpdates`), and rebuild. |
| `InstallCoordination` / bundle layout failure | Top-level folder reference inside the `.app` bundle named `Resources/` | Rename resource folders (for example `Shaders/` or `AppAssets/`) and keep `Resources/` out of the `.app` root. |

---

## 8. Capabilities Requiring Physical Hardware Verification

Automated macOS and iOS Simulator runs (including [`scripta/verify-external-ios-app`](../scripta/verify-external-ios-app)) prove compilation, Faber contract/unit behavior, Swift 6 strict-concurrency checks, and Simulator execution. They **cannot** substitute for physical-device verification of hardware- or OS-trust-bound capabilities:

| Capability | Why Simulator is insufficient | What to verify on a signed physical device |
| --- | --- | --- |
| **Keychain lock-state enforcement** (`apple:keychain/get_checked`, `exists_checked`) | Injected status codes and Simulator runs do not prove Secure Enclave or lock-state enforcement. | Locked-device lookup returns `status: "error"`, `error_kind: "locked"`, `os_status: -25308` (`errSecInteractionNotAllowed`) without blocking UI, logging secrets, or treating locked state as `"missing"`. See [README.md — Simulation vs. Signed-Device Lock-State Verification](../README.md#simulation-vs-signed-device-lock-state-verification). |
| **Associated Domains / Universal Links** (`apple:url/subscribe_inbound`) | Synthetic `NSUserActivity` calls do not prove Apple CDN AASA fetching or OS link claiming. | Live HTTPS AASA file, `com.apple.developer.associated-domains` entitlement, and opening an `https://<domain>/...` link from Messages/Notes/Safari on cold start and running app. See [README.md — Universal Links: Associated-Domain Setup & Signed Verification](../README.md#universal-links-associated-domain-setup--signed-verification). |
| **Taptic Engine haptics sensory check** (`apple:ios/haptics/*`) | Simulator has no Taptic Engine; `"accepted"` never proves perceptible physical actuation. | Physical iPhone actuation and style/intensity distinction (`soft` vs `rigid`, `light` vs `heavy`, notification pulses), plus non-crashing `"accepted"` behavior with System Haptics disabled or on devices without a Taptic Engine. See [README.md — iOS Haptic Feedback](../README.md#ios-haptic-feedback-appleioshaptics). |
| **`ASWebAuthenticationSession` redirect & cancel** (where used by an app) | Real system browser authentication sheets, cross-app redirects, and ephemeral session behavior differ on hardware. | Full redirect URI return into the originating scene, user cancel handling, and absence of stale session state on retry. |
| **Face ID / Touch ID biometrics** (where used by an app) | Simulated biometric enrollment does not exercise real Secure Enclave prompts or hardware lockouts. | Real prompt presentation, success, cancel, fallback, and biometric lockout handling on hardware. |

---

## 9. Relationship to External App Verification & CI

- **Automated external app check (unsigned, Simulator):** [`scripta/verify-external-ios-app`](../scripta/verify-external-ios-app) scaffolds a fresh app outside this repository, runs `faber check` / `faber test`, emits Swift, generates the Xcode project via XcodeGen, builds unsigned, launches on a selected Simulator, and verifies a Faber-only edit and rebuild.
- **CI (`.github/workflows/ci.yml`):** Never configures signing teams, certificates, API keys, `-allowProvisioningUpdates`, or physical devices. All CI checks remain strictly unsigned on `macos-15` runners.
- **Manual device runs:** Opt in explicitly using Sections 3–6 above only when targeting a specific physical device you control. TestFlight and App Store Connect distribution automation remain out of scope.
