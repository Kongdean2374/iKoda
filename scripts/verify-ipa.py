#!/usr/bin/env python3
"""Verify the actual IPA and extract it for Foundation localization checks."""
from __future__ import annotations

import argparse
from pathlib import Path, PurePosixPath
import plistlib
import stat
import struct
import subprocess
import zipfile

MACHO_MAGICS = {b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xce",
                b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca", b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca"}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def localized_file(root: Path, filename: str) -> Path:
    # SwiftPM may lowercase the directory name; both spellings are valid for Apple.
    candidates = [folder / filename for folder in root.iterdir()
                  if folder.is_dir() and folder.name.lower() == "zh-hant.lproj"]
    require(len(candidates) == 1 and candidates[0].is_file(),
            f"Missing compiled Traditional Chinese {filename}: {root}")
    return candidates[0]


def inspect_bundle(root: Path, version: str, build: str, apple_tools: bool = False) -> dict:
    info_path = root / "Info.plist"
    require(info_path.is_file(), f"Missing Info.plist: {root}")
    with info_path.open("rb") as file:
        info = plistlib.load(file)
    require(info.get("CFBundleShortVersionString") == version, f"Wrong release version in {root}")
    require(info.get("CFBundleVersion") == build, f"Wrong build number in {root}")
    executable = info.get("CFBundleExecutable", "")
    require(isinstance(executable, str) and executable not in ("", ".", "..")
            and Path(executable).name == executable and "\\" not in executable,
            f"Unsafe or missing executable name in {root}")
    binary = root / executable
    require(binary.is_file(), f"Missing executable: {binary}")
    require(bool(binary.stat().st_mode & stat.S_IXUSR), f"Executable permission missing: {binary}")
    with binary.open("rb") as file:
        require(file.read(4) in MACHO_MAGICS and binary.stat().st_size >= 32, f"Not a Mach-O executable: {binary}")
    localized_file(root, "Localizable.strings")
    if apple_tools:
        subprocess.run(["/usr/bin/plutil", "-lint", str(info_path)], check=True)
        for key, expected in (("CFBundleShortVersionString", version), ("CFBundleVersion", build)):
            actual = subprocess.check_output(["/usr/libexec/PlistBuddy", "-c", f"Print :{key}", str(info_path)], text=True).strip()
            require(actual == expected, f"PlistBuddy version mismatch: {root} {key}")
        description = subprocess.check_output(["/usr/bin/file", str(binary)], text=True).strip()
        require("Mach-O" in description, f"file did not recognize executable: {description}")
        subprocess.run(["/usr/bin/lipo", "-verify_arch", "arm64", str(binary)], check=True)
        print(description)
    return info


def verify_immersive_release(app: Path, main: dict, widget: dict) -> None:
    widget_bundle = app / "PlugIns/ChaiMusicWidgets.appex"
    for bundle, info in ((app, main), (widget_bundle, widget)):
        manifest = info.get("UIApplicationSceneManifest", {})
        scenes = manifest.get("UISceneConfigurations", {})
        require("CPTemplateApplicationSceneSessionRoleApplication" not in scenes,
                f"Retired CarPlay scene is still registered: {bundle.name}")
        require("KodaCarPlayAppGroup" not in info and not info.get("NSSupportsLiveActivities", False),
                f"Retired custom CarPlay configuration is still present: {bundle.name}")
        binary = (bundle / info["CFBundleExecutable"]).read_bytes()
        for marker in (b"CarPlayLyrics", b"CarPlayPlayerPublisher", b"CarPlaySceneDelegate", b"CarPlayPlayerWidget",
                       b"/FoundationModels.framework/", b"OnDeviceLyricEditor"):
            require(marker not in binary, f"Retired integration found in {bundle.name}: {marker.decode()}")
        metadata = bundle / "Metadata.appintents" / "extract.actionsdata"
        if metadata.is_file():
            require(b"CarPlay" not in metadata.read_bytes(), "Retired intent metadata is still present")
        require((bundle / "en.lproj/Localizable.strings").is_file(),
                f"Missing English strings: {bundle.name}")
    require((app / "Metadata.appintents/extract.actionsdata").is_file(), "General App Intent metadata is missing")
    with localized_file(app, "Localizable.strings").open("rb") as file:
        strings = plistlib.load(file)
    require("Immersive Listening" in strings and "Unlock Touch Controls" in strings,
            "The compiled app lacks the Immersive Listening localization resources")
    print("PASS: general widgets and App Intent metadata retained, with no retired CarPlay or lyrics AI integration.")


def verify_brand(app: Path, main: dict, widget: dict) -> None:
    require(main.get("CFBundleDisplayName") == "ChaiMusic" and main.get("CFBundleName") == "ChaiMusic",
            "The app must use the ChaiMusic display and bundle names")
    require(widget.get("CFBundleDisplayName") == "ChaiMusic", "Widget display name does not match")
    icons = main.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {})
    require(icons.get("CFBundleIconName") == "AppIcon" and (app / "Assets.car").is_file(),
            "ChaiMusic application icon resources are missing")
    require(main.get("CFBundleURLTypes") == [
        {"CFBundleURLName": "cc.chaihome.ChaiMusic", "CFBundleURLSchemes": ["chaimusic"]}
    ], "Unexpected deep-link scheme")
    require((app / "GPL-3.0.txt").read_bytes() == (Path(__file__).resolve().parents[1] / "LICENSE").read_bytes(),
            "Packaged GPL text is missing or differs from the source license")
    require(not any(app.rglob("*.xctest")), "Test bundle must remain outside the IPA")
    for root, info in ((app, main), (app / "PlugIns/ChaiMusicWidgets.appex", widget)):
        binary = (root / info["CFBundleExecutable"]).read_bytes()
        require(binary[:4] == b"\xcf\xfa\xed\xfe" and struct.unpack_from("<I", binary, 4)[0] == 0x0100000C,
                f"Expected a thin arm64 mach-o for {root.name}")
        require(b"ivors.Koda" not in binary and not (root / "_CodeSignature").exists(),
                f"Unexpected legacy identity or signature for {root.name}")
    print("PASS: ChaiMusic identity, icon, deep links, corresponding GPL and unsigned arm64 binaries.")

def verify(ipa: Path, output: Path, version: str, build: str, apple_tools: bool = False,
           immersive_release: bool = False) -> Path:
    require(not output.exists(), f"Verification output already exists: {output}")
    with zipfile.ZipFile(ipa) as archive:
        require(archive.testzip() is None, "IPA ZIP CRC validation failed")
        names = set()
        for item in archive.infolist():
            path = PurePosixPath(item.filename)
            require(not path.is_absolute() and ".." not in path.parts and "\\" not in item.filename,
                    f"Unsafe IPA member: {item.filename}")
            require(item.filename not in names, f"Duplicate IPA member: {item.filename}")
            require(not stat.S_ISLNK(item.external_attr >> 16), f"Unexpected IPA symlink: {item.filename}")
            names.add(item.filename)
        require("Payload/ChaiMusic.app/Info.plist" in names, "IPA does not contain Payload/ChaiMusic.app")
        output.mkdir(parents=True)
        archive.extractall(output)
        # Python's ZIP extraction does not preserve Unix executable permissions.
        for item in archive.infolist():
            mode = item.external_attr >> 16
            if stat.S_ISREG(mode):
                (output / item.filename).chmod(mode & 0o777)
    app = output / "Payload/ChaiMusic.app"
    main = inspect_bundle(app, version, build, apple_tools)
    require(main.get("CFBundleIdentifier") == "cc.chaihome.ChaiMusic", "App bundle identifier changed")
    require("iPhoneOS" in main.get("CFBundleSupportedPlatforms", []), "IPA is not an iOS device build")
    widget = inspect_bundle(app / "PlugIns/ChaiMusicWidgets.appex", version, build, apple_tools)
    require(widget.get("CFBundleIdentifier") == "cc.chaihome.ChaiMusic.Widgets", "Widget bundle identifier changed")
    if tuple(map(int, version.split("."))) >= (0, 9, 0):
        verify_brand(app, main, widget)
    if immersive_release:
        verify_immersive_release(app, main, widget)
        if tuple(map(int, version.split("."))) >= (0, 8, 1):
            require(main.get("CADisableMinimumFrameDurationOnPhone") is True,
                    "Missing ProMotion frame-duration setting")
            with localized_file(app, "Localizable.strings").open("rb") as file:
                strings = plistlib.load(file)
            require("Visualization Diagnostics" in strings and "Fit Lyrics to Available Space" in strings,
                    "Missing Immersive Refinement localization resources")
            if tuple(map(int, version.split("."))) >= (0, 8, 3):
                keys = ("Playback Integrity", "Playlist Loading Diagnostics", "Cloud Playlist Diagnostics")
                require(all(key in strings for key in keys), "Missing Playback Integrity localization resources")
            if tuple(map(int, version.split("."))) >= (0, 8, 2):
                require(all(key in strings for key in ("PCM Oscilloscope", "Rolling Amplitude",
                                                       "Segmented LED", "Lyric Interaction")),
                        "Missing Audio Visualization Overhaul localization resources")
            if tuple(map(int, version.split("."))) >= (1, 0, 0):
                keys = ("Audio Engine Pro", "Audio Engine Diagnostics", "Enhanced Audio", "Harmonic Detail (DSP)")
                with (app / "en.lproj/Localizable.strings").open("rb") as file:
                    english = plistlib.load(file)
                require(all(key in strings and key in english for key in keys),
                        "Missing Audio Engine Pro localization resources")
                binary = (app / main["CFBundleExecutable"]).read_bytes()
                require(b"AudioEnhancementProcessor" in binary, "Missing Audio Engine Pro DSP implementation")
    localized_file(app, "InfoPlist.strings")
    core = list(app.rglob("ChaiMusicCore_ChaiMusicCore.bundle"))
    require(len(core) == 1, "Expected one packaged ChaiMusicCore resource bundle")
    localized_file(core[0], "Localizable.strings")
    print(f"PASS: {ipa.name}; app/widget version {version} build {build}; valid executables and compiled zh-Hant resources.")
    if tuple(map(int, version.split("."))) >= (2, 0, 0):
        models = [model for model in app.rglob("AACBandModel.mlmodelc")
                  if model.is_dir() and any(file.is_file() and file.stat().st_size for file in model.rglob("*"))]
        require(len(models) == 1, "Expected one compiled AAC spectral repair model")
        require(isinstance(main.get("NSMotionUsageDescription"), str), "Missing optional headphone motion purpose")
        strings = plistlib.loads(localized_file(app, "Localizable.strings").read_bytes())
        english = plistlib.loads((app / "en.lproj/Localizable.strings").read_bytes())
        require(all(key in strings and key in english for key in
                    ("Neural Spatial Audio Engine", "Virtual Studio", "Record Next Full Song")),
                "Missing Neural Spatial Audio Engine translations")
    return app


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--apple-tools", action="store_true")
    parser.add_argument("--immersive-release", action="store_true")
    args = parser.parse_args()
    verify(args.ipa, args.output, args.version, args.build, args.apple_tools, args.immersive_release)


if __name__ == "__main__":
    main()
