#!/usr/bin/env python3
"""Validate the active product identity and enumerate the upstream compatibility exceptions."""
import json
import plistlib
import re
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PRODUCT = "ChaiMusic"
APP = "cc.chaihome.ChaiMusic"
WIDGET = APP + ".Widgets"
GROUP = "group." + APP


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(message)


def main() -> None:
    project = (ROOT / "ChaiMusic.xcodeproj/project.pbxproj").read_text()
    bundle_ids = re.findall(r"^\s+PRODUCT_BUNDLE_IDENTIFIER = ([\w.]+);", project, re.MULTILINE)
    require(sorted(bundle_ids) == sorted([APP, WIDGET, APP + ".UITests"] * 2), "Unexpected bundle identifiers")
    require(project.count("CODE_SIGN_ENTITLEMENTS = Signing/ChaiMusic.entitlements;") == 4,
            "App and Widget must share the group in both configurations")
    require("DEVELOPMENT_TEAM =" not in project, "Installer must select their own signing team")
    require(re.findall(r"MARKETING_VERSION = ([\d.]+);", project) == ["1.0.4"] * 4, "Version mismatch")
    entitlements = plistlib.loads((ROOT / "Signing/ChaiMusic.entitlements").read_bytes())
    require(entitlements == {"com.apple.security.application-groups": [GROUP]}, "Unexpected signing capabilities")
    plist = plistlib.loads((ROOT / "ChaiMusic-Info.plist").read_bytes())
    require(plist["CFBundleURLTypes"] == [{"CFBundleURLName": APP, "CFBundleURLSchemes": ["chaimusic"]}],
            "App deep-link registration does not match the product identity")
    require((ROOT / "ChaiMusic/GPL-3.0.txt").read_bytes() == (ROOT / "LICENSE").read_bytes(),
            "Bundled GPL differs from the repository license")
    icon = ROOT / "ChaiMusic/Assets.xcassets/AppIcon.appiconset"
    variants = [entry for entry in json.loads((icon / "Contents.json").read_text())["images"]
                if entry["idiom"] == "universal"]
    require([record.get("appearances", [{}])[0].get("value") for record in variants] == [None, "dark", "tinted"],
            "Standard, dark and tinted variants are required")
    for record in variants:
        data = (icon / record["filename"]).read_bytes()
        require(data[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack(">IIBB", data[16:26]) == (1024,1024,8,2),
                f"{record['filename']} must be an opaque 1024 px RGB PNG")
    allowed = re.compile(r"Koda for Android|Koda Android|koda-(?:backup|ios-library)\b"
                         r"|https://github\.com/(?:Ivorisnoob/(?:Koda-iOS|iKoda|Koda)|Kongdean2374/iKoda)"
                         r"|\biKoda\b|Koda iOS \(https://github\.com/Ivorisnoob/Koda-iOS\)"
                         r"|Koda/1\.0 \(https://github\.com/Ivorisnoob/Koda-iOS\)")
    residual = re.compile(r"\b(?:Koda|koda|KODA|ivors)\b|\bKoda(?:Core|Widgets|UITest|Icon)")
    paths = [p for name in ("ChaiMusic", "ChaiMusicWidgets", "ChaiMusicCore/Sources", "ChaiMusicUITests",
                            "Shared", ".github", "ChaiMusic.xcodeproj") for p in (ROOT / name).rglob("*")]
    for path in paths:
        if path.suffix in (".swift", ".strings", ".xcstrings", ".plist", ".pbxproj", ".xcscheme", ".yml"):
            for number, line in enumerate(path.read_text().splitlines(), 1):
                require(not residual.search(allowed.sub("", line)), f"Unexpected legacy identity: {path.relative_to(ROOT)}:{number}")
    print("PASS: ChaiMusic identities, sharing capability, icon variants, corresponding license and legacy exceptions.")


if __name__ == "__main__":
    main()
