#!/usr/bin/env python3
"""Game-free iOS source, sideloading, and DS gamepad sanity checks."""
import plistlib
import py_compile
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def fail(msg: str) -> None:
    print(f"FAIL: {msg}", file=sys.stderr)
    sys.exit(1)


def check_tracked_files() -> None:
    res = subprocess.run(
        ["git", "ls-files"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    tracked = [line.strip() for line in res.stdout.splitlines() if line.strip()]
    forbidden_exts = {".map", ".iso", ".xiso", ".p12", ".p8", ".mobileprovision", ".ipa"}
    for rel in tracked:
        p = Path(rel)
        if p.suffix.lower() in forbidden_exts:
            fail(f"Forbidden binary/payload tracked in git: {rel}")

    personal_re = re.compile(r"/Users/[A-Za-z0-9._-]+/")
    scan_paths = [
        rel for rel in tracked
        if rel == "README.md"
        or rel.startswith("port/ios/")
        or rel.startswith("tools/ios_")
        or rel.startswith(".github/workflows/checks.yml")
    ]
    for rel in scan_paths:
        path = ROOT / rel
        if not path.is_file() or path.suffix.lower() in {".png", ".jpg", ".webp", ".icns"}:
            continue
        text = path.read_text(encoding="utf-8", errors="ignore")
        m = personal_re.search(text)
        if m:
            fail(f"Personal home path '{m.group(0)}' found in {rel}")
    print(f"OK: checked {len(tracked)} tracked files (no game payloads, signing keys, or personal paths)")


def check_ios_plist() -> None:
    plist_path = ROOT / "port/ios/Info.plist"
    with plist_path.open("rb") as f:
        info = plistlib.load(f)
    if info.get("UIFileSharingEnabled") is not True:
        fail("port/ios/Info.plist must set UIFileSharingEnabled=true for Files app / sideloading")
    if info.get("LSSupportsOpeningDocumentsInPlace") is not True:
        fail("port/ios/Info.plist must set LSSupportsOpeningDocumentsInPlace=true")
    if info.get("CFBundleExecutable") != "HaloCE":
        fail("port/ios/Info.plist CFBundleExecutable must be HaloCE")
    print("OK: port/ios/Info.plist sideloading and document-sharing keys verified")


def check_python_tools() -> None:
    scripts = sorted((ROOT / "tools").glob("ios_*.py"))
    if not scripts:
        fail("No tools/ios_*.py scripts found")
    for s in scripts:
        py_compile.compile(str(s), doraise=True)
    print(f"OK: compiled {len(scripts)} tools/ios_*.py scripts")


def check_ds_skin_and_touch() -> None:
    skin_m = (ROOT / "port/ios/host/HaloDSSkin.m").read_text(encoding="utf-8")
    touch_m = (ROOT / "port/ios/host/host_touch.m").read_text(encoding="utf-8")

    # Verify old vertical plates, LED dots, and action labels are gone
    for banned in ("ledPip", "draw_hex_bolt", '@"GRENADE"', '@"SWAP G"', '@"MOVE"', '@"LOOK"', '@"FIRE"', '@"LIGHT"', '@"PAUSE"'):
        if banned in skin_m:
            fail(f"Stale visual element {banned} still present in port/ios/host/HaloDSSkin.m")
    for banned in ('@"FIRE"', '@"GREN"', '@"LIGHT"', '@"SWAP"', '@"PAUSE"', '@"HIDE"', '@"SHOW"'):
        if banned in touch_m:
            fail(f"Stale action label {banned} still present in port/ios/host/host_touch.m")

    # Verify authentic Xbox controls + Switch-style helpers are present
    for required in ('@"LT"', '@"LB"', '@"RT"', '@"RB"', '@"BACK"', '@"START"', "createDropPath", "renderCircleButton", "renderDropButton", "renderPillButton"):
        if required not in skin_m:
            fail(f"Missing expected control/helper {required} in port/ios/host/HaloDSSkin.m")
    for required in ('@"RT"', '@"LT"', '@"RB"', '@"LB"', '@"START"', '@"BACK"', "make_drop_path", "make_eye_icon_path", "halo_trackpad_gain", "push_trackpad_look", "stepTrackball:"):
        if required not in touch_m:
            fail(f"Missing expected control/helper {required} in port/ios/host/host_touch.m")
    print("OK: HaloDSSkin.m and host_touch.m Switch-style Xbox control invariants verified")


def main() -> None:
    check_tracked_files()
    check_ios_plist()
    check_python_tools()
    check_ds_skin_and_touch()
    print("ALL HALO iOS SOURCE CHECKS PASSED")


if __name__ == "__main__":
    main()
