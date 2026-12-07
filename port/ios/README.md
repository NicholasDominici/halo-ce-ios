# Build and install Halo: CE on iPhone and iPad

This directory builds a native ARM64 iOS app around the existing game's ILP32
runtime. It uses SDL3, OpenGL ES 3, UIKit touch controls, and the user's original
Xbox map files. The game files are separate from the application and are never
included in source control.

The Home Screen name is **Halo: CE**. The portable ILP32 runtime lives in
`port/runtime`; UIKit, Darwin, touch, audio, and the native loader live here.
The Android app, Gradle/NDK targets, Java activities, and Android host services
have been removed from this branch.

The icon adapts the user's supplied
Master Chief artwork into an opaque square; iOS applies its rounded icon mask.
The source is `Icon-Artwork.png`, with device sizes in
`Assets.xcassets/AppIcon.appiconset`. See [icon notes](ICON.md) for the prompt.

## Build

Use an Apple Silicon Mac with Xcode, its iOS SDK, Python 3, CMake, Ninja, LLVM
and LLD. The validated toolchain is Xcode 27 and Homebrew LLVM/LLD 23.1.2.
The deployment target is iOS 16, but older OS versions have not been validated.
Install dependencies using `brew install cmake ninja llvm lld sdl3 pkgconf`.
Open Xcode once to accept its license and install the iOS platform. Ensure
`xcode-select -p` points into full Xcode, not only Command Line Tools.
For signed device builds, add your Apple account in Xcode Settings > Accounts.
Your provisioning profile must cover the device and chosen bundle identifier.
See [Apple's device setup guide](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices).

From the repository root:

```sh
# Native ARM64 simulator app (no signing).
python3 tools/ios_build.py --simulator

# Device app, signed with your Apple development team.
python3 tools/ios_build.py --team YOUR_TEAM_ID --bundle-id com.yourname.haloce

# Unsigned device IPA (no Apple account needed to build).
python3 tools/ios_build.py --unsigned --ipa dist/Halo-CE-iOS-unsigned.ipa
```

The script fetches pinned Khronos headers, SDL release-3.4.16 and musl 1.2.5,
compiles the guest, embeds it into signed application text, and builds the host.
Specify `--llvm` and `--lld` for non-default toolchain locations.
Game assertions remain enabled. An Xcode `Release` host configuration does not
disable the game's assertions. PGO and LTO are disabled for this initial port.

Outputs:

- `build/ios/app-device/Release-iphoneos/HaloCE.app`
- `build/ios/app-simulator/Release-iphonesimulator/HaloCE.app`
- `build/ios/app-unsigned/Release-iphoneos/HaloCE.app`
- `dist/Halo-CE-iOS-unsigned.ipa` and its `.sha256` checksum when requested

The default bundle identifier is `org.haloce.ios`. Set `--bundle-id` to one
covered by your signing profile. `--ipa PATH` can also package a signed build;
only unsigned builds are suitable for this project's public release workflow.
Code signing and provisioning must succeed
before installation. No jailbreak, JIT entitlement, or writable executable
memory is used.

## Install and add game data

The cache validator accepts these exact Xbox v5 cache builds on iOS:

- PAL: `01.01.14.2342`
- NTSC-US: `01.10.12.2276` (experimental compatibility)

### Import on the device

1. Sign/install the IPA with your own account, then open **Halo: CE**.
2. Tap **Choose Halo XISO** and select your `.iso` or `.xiso` in Files (On My
   iPhone/iPad, iCloud Drive, or another Files provider). Compressed ZIP/7z
   archives and PC/MCC disc images are not supported.
3. The app validates the Xbox filesystem, cache version/build, and complete
   campaign map set before copying. A progress bar shows extraction; Cancel
   safely stops it. Once finished, the game starts automatically.

The image is opened through the system document picker with coordinated,
security-scoped access. A cloud image may need to download before extraction.
Leave enough local storage for its maps as well as any local XISO copy.
Nothing is fetched from a game-download service, and the source image is never
modified or deleted. After import, subsequent launches use the extracted maps.

You can also copy **one** `.iso` or `.xiso` directly into Halo: CE's Documents
folder using Finder's Files tab or Files > On My iPhone/iPad > Halo: CE, then
launch the app. It detects and imports that image when game data is missing.
If several images are present, choose one with the picker. After a successful
import, deleting the extra XISO copy from the app folder can reclaim storage.

Imports run in a private staging directory. Invalid or cancelled imports do
not replace existing maps. Interrupted imports are cleaned up on next launch;
existing maps displaced during the final move are restored if needed. Saves
and profiles stay in `Documents/save` throughout.

### Install a source build

List devices with `xcrun devicectl list devices`. Enable Developer Mode when
iOS requests it, pair/trust the Mac, and keep the device unlocked during
installation. Replace `DEVICE_UDID` and the example bundle identifier with
your device and the ID used for signing.

```sh
xcrun devicectl device install app --device DEVICE_UDID \
  build/ios/app-device/Release-iphoneos/HaloCE.app
xcrun devicectl device process launch --device DEVICE_UDID com.yourname.haloce
```

Downloaded or locally built unsigned IPAs must be signed with your own Apple account
before iOS will run them. The unsigned IPA omits `_CodeSignature` and
`embedded.mobileprovision` and enables Files app sharing (`UIFileSharingEnabled` and
`LSSupportsOpeningDocumentsInPlace`), so it can be signed directly with:

- **[Sideloadly](https://sideloadly.io/faq)** (USB drag-and-drop)
- **[AltStore](https://faq.altstore.io/) / [SideStore](https://sidestore.io/)**
- **[LiveContainer](https://github.com/LiveContainer/LiveContainer)** (no JIT required)

Follow your signing tool's refresh instructions before the provisioning profile expires.
Keep the same account and bundle identifier when updating to preserve `Documents/save`.

### Optional manual extraction

The Mac helper remains available for inspecting your XISO or preparing maps
manually. It preserves original bytes and records build IDs, sizes and SHA-256
hashes. Existing output files are never replaced.

```sh
python3 tools/ios_extract_assets.py '/path/to/Halo.xiso.iso'
python3 tools/ios_extract_assets.py '/path/to/Halo.xiso.iso' --output assets
xcrun devicectl device copy to --device DEVICE_UDID \
  --domain-type appDataContainer --domain-identifier com.yourname.haloce \
  --source assets/maps --destination Documents/maps
```

Keep `maps` directly inside Documents. `config.toml`, `debug.txt`, and
`ios-runtime.log` are available there for diagnostics. Back up `Documents/save`
before uninstalling or changing bundle IDs.

## Controls

### Resolution

Native physical display resolution is the default, with a Retina drawable and
matching internal color/depth targets. The game retains its original logical
layout coordinates, so the HUD and touch controls keep their size.

For a lower GPU workload, edit the existing `[display]` section of
`Documents/config.toml` and relaunch:

```toml
render_height = 0 # Native (default); 1080, 720, or 480 render fewer pixels
screen_width = 0  # Fit the display; 640 selects original 4:3
```

The renderer preserves the selected aspect ratio and caps the render size to
the drawable and GPU texture limit. Existing configuration files without
`render_height` automatically use native resolution. Anti-aliasing and an
in-app graphics settings menu are not implemented yet.

### Touch and controller input

The on-screen gamepad mirrors the authentic Xbox controller layout:
- **Left dynamic thumbstick** moves, and any empty area on the **right half** acts as a **trackpad swipe-to-look** surface (direct 1:1 relative camera deltas with smoothstep velocity acceleration `1.0x–2.4x`, trackball flick coasting with instant touch-down brake, and automatic zoom magnification scaling).
- **D-pad** navigates menus and maps to the 4 directional arrows.
- **Face diamond (`A`, `B`, `X`, `Y`)** in Xbox layout (A bottom, B right, X left, Y top), **sculpted teardrop shoulders (`LT`, `LB`, `RT`, `RB`)**, stick clicks (**`L3`**, **`R3`**), and capsule system pills (**`BACK`**, **`START`**).
- The circular **eye icon** at top center hides/shows the touch controls. When a physical controller (Xbox, PlayStation DualSense, or MFi) connects, touch controls hide automatically and player one shares input cleanly.
- On **iPhone Duo**, half-folded clamshell and portrait DS Mode splits gameplay cleanly onto the upper display and renders a dedicated lower controller deck with the UNSC Eagle emblem. On the folded cover display, the app locks to landscape and scales the left stick down by 15% for comfortable thumb reach.

Developer console messages, frame counters, profiling text and the menu's build label are omitted
from the game picture. Diagnostic log files remain available in Documents.
Internet invite hosting and clipboard joining default to off on iOS. Local/network multiplayer is
not yet validated. Bink intro videos remain unsupported by the upstream port.

## How the port works

The game relies on 32-bit pointers in its data structures. Apple's current
ARM64 iOS binaries require their first 4 GB of address space to remain unmapped,
so the game's 32-bit pointers are represented as offsets into an aligned
native arena. This is native compiled code, not an Android emulator.

`tools/ios_asm_convert.py` lifts compiled guest memory accesses and indirect
branches into an aligned 4 GB arena using reserved registers x15 and x27.
Guest pointer values and structure layouts stay 32-bit. PC-relative addresses
are normalized back to guest offsets. A small signed assembly entry switches
to an arena stack; host bridges translate pointers at the ABI boundary.

Guest code is embedded in the app's signed `__TEXT` and aliased into the arena
read/execute with `vm_remap`. Guest data is separately writable. The host
translates Linux/musl calls to Darwin and handles Apple's 16 KB pages. Explicit
Xbox 4 KB read-only regions protect only complete native pages, preserving
writable neighboring buffers. Texture dirty tracking works at 16 KB granularity
and serializes protection changes against concurrent streaming writers.

The generated bridge resolves all guest imports before entering the game.
The portable runtime and assembly conversion tools were derived from the
upstream ARM64 port, with the iOS host and address model implemented here.
SDL/UIKit calls stay on the UI thread; guest workers and audio callbacks run on
arena stacks with the same translation convention.
The audio worker stages mixed PCM for the SDL callback to submit on its own
thread. This avoids taking SDL's stream lock from a worker while the callback
holds that lock and waits for the worker.

## Regression checks

```sh
brew install sdl3 pkgconf  # Native macOS SDL library for the audio regression.
python3 tools/ios_test.py
```

This executes the translated guest on signed native pages and checks 32-bit
structure layout, global/stack access, function pointers, atomic operations,
and zero-extension of addresses. A separate stress test covers concurrent
texture page tracking, fresh zeroed mappings, and the map inflater's writable
4 KB tail beside a read-only buffer.
The SDL regression checks 100 callbacks and 134,144 exact PCM samples,
including reused guest stack buffers and a request larger than 64 KB.
The native XISO importer is tested under AddressSanitizer and UBSan with
synthetic disc images: exact byte preservation, supported builds, invalid
headers, missing maps, truncated extents, cycles, unsafe names, duplicate
files, cancellation/retry, existing files, and malformed directory mutations.

These tests do not replace a device campaign test. See [the validation record](VALIDATION.md)
for observed device/simulator behavior and remaining limitations.

## Simulator

Build with `--simulator`, then select and boot an ARM64 iPhone or iPad simulator
in Xcode. With exactly one simulator booted:

```sh
xcrun simctl install booted build/ios/app-simulator/Release-iphonesimulator/HaloCE.app
HALO_SIM_DATA=$(xcrun simctl get_app_container booted org.haloce.ios data)
cp -R assets/maps "$HALO_SIM_DATA/Documents/maps"
xcrun simctl launch booted org.haloce.ios
```

Use an explicit simulator ID instead of `booted` when more than one is running.
To exercise the in-app import instead, copy an XISO into the simulator app's
Documents folder and launch without a maps folder.
The manual copy command assumes `Documents/maps` does not yet exist; avoid nesting a
second `maps` directory. Simulator graphics are slow; validate performance on
a physical device.

## Troubleshooting

- **Signing fails:** check the Apple account in Xcode, team ID, unique bundle
  identifier, device registration, and profile expiration. The script permits
  Xcode provisioning updates; it never supplies somebody else's certificate.
- **App fails to launch:** confirm it was signed for your device, trust the
  developer if requested, and enable Developer Mode. An unsigned IPA will not launch.
- **Menu never appears or maps fail validation:** check `Documents/maps/ui.map`,
  confirm exact original Xbox build IDs above, and inspect `ios-runtime.log`
  and `debug.txt`. A directory named `Documents/maps/maps` is incorrect.
- **Changing your bundle ID:** iOS treats this as a separate app/container.
  Keep the same ID when updating and back up `Documents/save` before uninstalling.
- **Audio issues:** share device/OS and output route along with the runtime
  log. The regression suite checks PCM handoff; it does not test every route.
