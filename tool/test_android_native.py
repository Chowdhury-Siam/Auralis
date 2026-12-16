import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parent.parent
SPEC = importlib.util.spec_from_file_location("verify_android", ROOT / "tool/verify-android.py")
VERIFY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFY)


def library(symbols, alignment=16384):
    data = bytearray(120)
    data[:6] = b"\x7fELF\x02\x01"
    struct.pack_into("<H", data, 18, 183)
    struct.pack_into("<Q", data, 32, 64)
    struct.pack_into("<HH", data, 54, 56, 1)
    struct.pack_into("<IIQQQQQQ", data, 64, 1, 5, 0, 0, 0, 120, 120, alignment)
    return data + b"\0".join(symbols.encode().split())


class NativeApkTests(unittest.TestCase):
    def apk(self, folder, *, jni=True, flutter=False, alignment=16384):
        result = Path(folder) / "test.apk"
        prefix = "lib/arm64-v8a/"
        with zipfile.ZipFile(result, "w") as archive:
            archive.writestr("AndroidManifest.xml", "manifest")
            archive.writestr("classes.dex", "classes")
            archive.writestr(prefix + "libauralis_core.so", library(
                "auralis_core_abi auralis_library_select auralis_media_cursor_open "
                "auralis_cache_trim auralis_metadata_scores auralis_catalogue_page "
                "auralis_artist_summary auralis_td_poll_media auralis_spectrum_power"
            ))
            archive.writestr(prefix + "libtdjson.so", library(
                "td_create_client_id td_send td_receive td_execute"
            ))
            archive.writestr(prefix + "libmpv.so", library(""))
            archive.writestr(prefix + "libauralis_mpv_jni.so", library(""))
            if jni:
                archive.writestr(prefix + "libauralis_core_jni.so", library("", alignment))
            if flutter:
                archive.writestr(prefix + "libflutter.so", library(""))
        return result

    def test_native_archive_requires_bridge_and_rejects_flutter_and_unaligned_segments(self):
        with tempfile.TemporaryDirectory() as temp:
            VERIFY.verify_apk(self.apk(temp), "arm64-v8a", standalone=True)
            for kwargs, reason in [
                ({"jni": False}, "libauralis_core_jni"),
                ({"flutter": True}, "Flutter"),
                ({"alignment": 4096}, "16 KiB"),
            ]:
                with self.subTest(kwargs=kwargs), self.assertRaisesRegex(ValueError, reason):
                    VERIFY.verify_apk(self.apk(temp, **kwargs), "arm64-v8a", standalone=True)
