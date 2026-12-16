#!/usr/bin/env python3
"""Reject incomplete/wrong-ABI APKs and native libraries incompatible with 16 KiB pages."""
import re
import struct
import sys
from pathlib import Path
import xml.etree.ElementTree as ET
import zipfile


def verify_elf(data, abi):
    if len(data) < 64 or data[:6] != b"\x7fELF\x02\x01":
        raise ValueError("Expected a little-endian 64-bit ELF library.")
    machine = struct.unpack_from("<H", data, 18)[0]
    if machine != {"arm64-v8a": 183, "x86_64": 62}[abi]:
        raise ValueError("Native library belongs to a different ABI.")
    offset = struct.unpack_from("<Q", data, 32)[0]
    entry, count = struct.unpack_from("<HH", data, 54)
    if entry < 56 or not 1 <= count <= 1000 or offset + entry * count > len(data):
        raise ValueError("Invalid ELF program headers.")
    loads = 0
    for i in range(count):
        header = struct.unpack_from("<IIQQQQQQ", data, offset + i * entry)
        if header[0] == 1:
            loads += 1
            if header[7] < 16384 or header[2] % 16384 != header[3] % 16384:
                raise ValueError("Native library does not support 16 KiB load alignment.")
    if not loads:
        raise ValueError("Native library has no loadable segments.")


def verify_apk(path, abi, *, standalone=False):
    with zipfile.ZipFile(path) as archive:
        if archive.testzip() is not None:
            raise ValueError("Damaged APK.")
        names = set(archive.namelist())
        required = ["AndroidManifest.xml", "classes.dex", f"lib/{abi}/libtdjson.so", f"lib/{abi}/libauralis_core.so"]
        if standalone:
            required += [f"lib/{abi}/{name}" for name in ("libauralis_core_jni.so", "libauralis_mpv_jni.so", "libmpv.so")]
            if any(name.endswith("/libflutter.so") for name in names):
                raise ValueError("A standalone APK cannot depend on Flutter.")
        else:
            required += [f"lib/{abi}/{library}" for library in
                         ("libmpv.so", "libmediakitandroidhelper.so", "libflutter.so")]
        for name in required:
            if name not in names:
                raise ValueError(f"APK is missing {name}")
        for name in names:
            if name.startswith("lib/") and name.endswith(".so"):
                if name.split("/")[1] != abi:
                    raise ValueError("Unexpected ABI in the APK.")
                verify_elf(archive.read(name), abi)
        core = archive.read(f"lib/{abi}/libauralis_core.so")
        for symbol in (b"auralis_core_abi", b"auralis_library_select", b"auralis_media_cursor_open",
                       b"auralis_cache_trim", b"auralis_metadata_scores", b"auralis_catalogue_page",
                       b"auralis_artist_summary", b"auralis_td_poll_media", b"auralis_spectrum_power"):
            if symbol not in core:
                raise ValueError("Required Rust Library exports are missing.")
        td = archive.read(f"lib/{abi}/libtdjson.so")
        for symbol in (b"td_create_client_id", b"td_send", b"td_receive", b"td_execute"):
            if symbol not in td:
                raise ValueError("TDLib JSON exports are missing.")


def verify_source(root):
    android = root / "android"
    wrapper = (android / "gradle/wrapper/gradle-wrapper.properties").read_text()
    version = re.search(r"distributionUrl=.*gradle-(\d+)\.(\d+)(?:\.(\d+))?-bin\.zip", wrapper)
    assert version, "A pinned Gradle binary distribution is required."
    # Flutter 3.47.1 rejects Gradle below 8.14 before applying the app plugin.
    assert tuple(int(v or 0) for v in version.groups()) >= (8, 14, 0), "Flutter 3.47.1 requires Gradle 8.14 or newer."
    assert re.search(r"(?m)^distributionSha256Sum=[a-f0-9]{64}$", wrapper), "Gradle distribution checksum is required."
    manifest = ET.parse(android / "app/src/main/AndroidManifest.xml").getroot()
    ns = "{http://schemas.android.com/apk/res/android}"
    permission_nodes = manifest.findall("uses-permission") + manifest.findall("uses-permission-sdk-23")
    permissions = {node.get(ns + "name") for node in permission_nodes}
    assert "android.permission.REQUEST_INSTALL_PACKAGES" in permissions
    build = (android / "app/build.gradle.kts").read_text()
    assert 'applicationId = "com.auralis.siam"' in build
    assert 'namespace = "com.auralis.siam"' in build
    provider = manifest.find("application/provider")
    assert provider is not None and provider.get(ns + "exported") == "false"
    assert provider.get(ns + "authorities") == "${applicationId}.updates"
    paths = ET.parse(android / "app/src/main/res/xml/update_paths.xml").getroot()
    assert [(node.tag, node.get("path")) for node in paths] == [("cache-path", "auralis-updates/")]
    assert "android.permission.INTERNET" in permissions
    assert "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK" in permissions
    assert "android.permission.MANAGE_EXTERNAL_STORAGE" not in permissions
    # Snapshots use the legacy public Downloads directory on Android 7–9.
    for node in permission_nodes:
        if node.get(ns + "name") == "android.permission.WRITE_EXTERNAL_STORAGE":
            assert node.get(ns + "maxSdkVersion") == "28", "Snapshot storage permission must be capped at API 28."
    # The device-library source was removed. Explicit document/video pickers
    # use URI grants and must not reintroduce broad storage/media permissions.
    retired_media_permissions = {
        "android.permission.READ_EXTERNAL_STORAGE",
        "android.permission.READ_MEDIA_AUDIO",
        "android.permission.READ_MEDIA_VIDEO",
        "android.permission.READ_MEDIA_VISUAL_USER_SELECTED",
    }
    unexpected = retired_media_permissions & permissions
    assert not unexpected, f"Removed device library must not request media permissions: {sorted(unexpected)}"
    assert manifest.find("application").get(ns + "allowBackup") == "false"
    assert (android / "gradle/wrapper/gradle-wrapper.jar").stat().st_size > 1000
    for name in ("gradlew", "gradlew.bat", "app/src/main/kotlin/com/auralis/siam/MainActivity.kt",
                 "shared/src/main/kotlin/com/auralis/siam/VaultCipher.kt",
                 "shared/src/main/kotlin/com/auralis/siam/AndroidUpdateInstaller.kt"):
        assert (android / name).is_file(), name
    assert b"\r\n" not in (android / "gradlew").read_bytes()
    for name in ("key.properties", "auralis-release.jks"):
        assert not (android / name).exists(), f"Private/generated Android file: {name}"


if __name__ == "__main__":
    if sys.argv[1:] == ["--source-only"]:
        verify_source(Path(__file__).resolve().parents[1])
        print("Android source checks passed.")
    else:
        verify_apk(Path(sys.argv[1]), sys.argv[2], standalone="--standalone" in sys.argv[3:])
        print("APK native ABI, JSON exports and 16 KiB ELF alignment checks passed.")
