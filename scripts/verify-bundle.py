#!/usr/bin/env python3
"""Check the flat paths used by Bundle.main in an unsigned app or exported IPA."""
import hashlib
import json
from pathlib import Path
import plistlib
import re
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
GOLDEN = """idle walk run jump turnHead pawLibrary rollLibrary bark sitDown sitIdle
standUp lieDown lieIdle riseFromLie scratchEar shakeOff playBow lookUp""".split()
SPANIEL = "idle walk run eat sit sit-down sit-idle stand-up".split()


def verify(app):
    versions = re.findall(r'^\s*CURRENT_PROJECT_VERSION:\s*"(\d+)"\s*$',
                          (ROOT / "project.yml").read_text(), re.MULTILINE)
    if len(versions) != 1 or int(versions[0]) < 27:
        raise ValueError("Expected one AR Pet build number of at least 27")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != "com.lennywang1331.arpetdemo" or info["CFBundleVersion"] != versions[0]:
        raise ValueError("Bundle identity or build number does not match AR Pet project.yml")
    for permission in ("Camera", "Microphone", "SpeechRecognition"):
        if not info.get(f"NS{permission}UsageDescription"):
            raise ValueError(f"Missing {permission} usage description")

    catalog = json.loads((ROOT / "MotionData/catalog.json").read_text())
    resources = {f"{name}.usdz" for name in GOLDEN}
    resources.update(f"spaniel-{name}.usdz" for name in SPANIEL)
    resources.update("motion-" + clip["id"] + ".json" for clip in catalog["clips"])
    resources.update({"motion-catalog.json", "bark.m4a",
                      "arpet-fur-roughness.png", "arpet-fur-normal-soft.png",
                      "spaniel-coat.jpg", "spaniel-normal.jpg"})
    if len(resources) != 52:
        raise ValueError("Unexpected number of unique AR Pet resources")
    for name in sorted(resources):
        data = (app / name).read_bytes()
        if not data:
            raise ValueError(f"Empty app asset: {name}")
        # Xcode can transcode PNGs when copying the app resources.
        if name.endswith(".png"):
            if not data.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError(f"Invalid PNG asset: {name}")
        else:
            expected = (ROOT / "Assets" / name).read_bytes()
            if hashlib.sha256(data).digest() != hashlib.sha256(expected).digest():
                raise ValueError(f"Packaged asset differs from generated asset: {name}")
    print(f"Verified AR Pet build {versions[0]}, {len(resources)} assets including both dogs and all 20 bank clips")


if __name__ == "__main__":
    path = Path(sys.argv[1])
    if path.suffix == ".ipa":
        with zipfile.ZipFile(path) as ipa:
            applications = [p for p in zipfile.Path(ipa, "Payload/").iterdir() if p.name.endswith(".app")]
            if len(applications) != 1:
                raise ValueError("Expected exactly one application in IPA")
            verify(applications[0])
    else:
        verify(path)
