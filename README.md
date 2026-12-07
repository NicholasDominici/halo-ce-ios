# Halo: Combat Evolved for iPhone, iPad, and Apple TV

[![Source checks](https://github.com/NicholasDominici/halo-ce-ios/actions/workflows/checks.yml/badge.svg)](https://github.com/NicholasDominici/halo-ce-ios/actions/workflows/checks.yml)

Halo: Combat Evolved running natively on Apple Silicon iOS, iPadOS, and tvOS devices with OpenGL ES 3, SDL3, physical controller support, and an iPhone Duo DS-mode touch gamepad. **No JIT or jailbreak is required.** Built on [OpenCE](https://github.com/OpenCommunityEdition/OpenCE) (forked from [bnunu/halo-1](https://github.com/bnunu/halo-1)).

Provide your own original Xbox **Halo: Combat Evolved disc image** (`.xiso` or `.iso`). This repository contains only source code and build tools; it does not contain any Microsoft or Bungie game assets.

## Install it yourself

You need an **Apple Silicon Mac**, **Xcode**, an iPhone/iPad running **iOS/iPadOS 16 or newer** (iOS/iPadOS 26+ recommended), and your own Halo: CE Xbox `.xiso` / `.iso` disc image. **No JIT or jailbreak is required.**

1. **Prepare the Mac.** Open Xcode once to accept its license and install the iOS platform, and make sure `xcode-select -p` points to full Xcode. Install [Homebrew](https://brew.sh/) if needed, then install the build tools:

   ```sh
   brew install cmake ninja llvm lld sdl3 pkgconf
   ```

2. **Clone the repository and build an unsigned IPA:**

   ```sh
   git clone https://github.com/NicholasDominici/halo-ce-ios.git
   cd halo-ce-ios
   python3 tools/ios_build.py --unsigned --ipa dist/Halo-CE-iOS-unsigned.ipa
   ```

   This builds the native ARM64 iOS app and packages `dist/Halo-CE-iOS-unsigned.ipa` (plus its `.sha256` checksum) without needing an Apple Developer account during the build.

3. **Install on your iPhone or iPad.** Choose whichever sideloading method you prefer:

   ### Option A: AltStore, SideStore, Sideloadly, or LiveContainer (Recommended)

   The unsigned IPA is packaged specifically for community sideloaders — no stale `_CodeSignature` or `embedded.mobileprovision`, and Files app document sharing (`UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`) is enabled out of the box:

   - **[Sideloadly](https://sideloadly.io/)**: connect your iPhone/iPad via USB, drag `dist/Halo-CE-iOS-unsigned.ipa` into Sideloadly, enter your Apple ID, and click **Start**.
   - **[AltStore](https://altstore.io/) / [SideStore](https://sidestore.io/)**: transfer `dist/Halo-CE-iOS-unsigned.ipa` to your device (AirDrop or Files), tap **+** in AltStore/SideStore, and select the IPA.
   - **[LiveContainer](https://github.com/LiveContainer/LiveContainer)**: import the unsigned IPA directly into LiveContainer; no JIT is required.

   > **Free Apple ID vs. Paid Apple Developer account:** Free Apple IDs work out of the box (re-sign every 7 days). Paid Apple Developer accounts sign for 1 year. Keep the same account and bundle ID when updating so your saves in `Documents/save` stay intact.

   ### Option B: Direct Xcode signing & USB install

   If your Apple account is signed into **Xcode → Settings → Accounts**:

   1. Connect your iPhone/iPad via USB, unlock it, tap **Trust**, and enable **Settings → Privacy & Security → Developer Mode**.
   2. Build and sign with your Team ID and a unique bundle identifier:

      ```sh
      python3 tools/ios_build.py --team YOUR_TEAM_ID --bundle-id com.yourname.haloce
      ```

   3. Find your device identifier with `xcrun devicectl list devices`, then install and launch:

      ```sh
      xcrun devicectl device install app --device DEVICE_UDID \
        build/ios/app-device/Release-iphoneos/HaloCE.app
      xcrun devicectl device process launch --device DEVICE_UDID com.yourname.haloce
      ```

4. **Import your Halo: CE Xbox disc image on device:**

   - Open **Halo: CE**, tap **Choose Halo XISO**, and select your `.iso` or `.xiso` from Files (On My iPhone/iPad or iCloud Drive).
   - Or copy a single `.iso`/`.xiso` directly into **Files → On My iPhone/iPad → Halo: CE** and launch the app.
   - Supported Xbox v5 cache builds: PAL `01.01.14.2342` and NTSC-US `01.10.12.2276`. The app validates and extracts `maps/` locally; your source disc image is never modified.

## What this iOS port adds

- **Native ARM64 ILP32 runtime**: compiles Halo: CE's game code natively for Apple Silicon iOS with an aligned 4 GB arena and signed `__TEXT` remapping — no emulator, no JIT, no jailbreak.
- **Native Retina resolution**: renders at your display's native resolution by default, with optional `render_height` and `screen_width` overrides in `Documents/config.toml`.
- **iPhone Duo DS Mode & Xbox touch gamepad**:
  - Half-folded and unfolded portrait DS Mode splits gameplay cleanly onto the upper display and places a clean anodized Spartan deck with the UNSC Eagle emblem on the lower display.
  - Switch-port unified button styling with authentic Xbox controls: 3D beveled `A`/`B`/`X`/`Y` face domes, sculpted teardrop `LT`/`LB`/`RT`/`RB` shoulders, `L3`/`R3`, capsule `BACK`/`START` pills, circular visibility toggle icon, sculpted 8-way cross D-pad, enlarged dynamic left thumbstick (15% more compact on the folded Duo cover screen), and right-half **trackpad swipe-to-look** aiming (1:1 relative motion with smoothstep velocity acceleration, trackball flick inertia, instant touch-down braking, and automatic zoom scaling).
- **Physical controllers**: Xbox, PlayStation DualSense, and MFi controllers connect automatically and hide the on-screen touch controls while connected.
- **In-app XISO importer**: security-scoped Files picker with integrity checks, atomic staging, cancellation, and preserved `Documents/save` profiles.

## Detailed guides & upstream

- **iOS build, simulator, troubleshooting, and regression suite**: [port/ios/README.md](port/ios/README.md)
- **iOS validation notes**: [port/ios/VALIDATION.md](port/ios/VALIDATION.md)
- **Upstream OpenCE** (Linux, Windows, Android, Web, multiplayer & co-op): [OpenCommunityEdition/OpenCE](https://github.com/OpenCommunityEdition/OpenCE) · [bnunu/halo-1](https://github.com/bnunu/halo-1)
