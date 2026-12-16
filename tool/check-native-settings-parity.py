#!/usr/bin/env python3
"""Check the nine native settings directory entries against the Flutter source."""
from pathlib import Path
import re

root = Path(__file__).resolve().parents[1]
source = (root / 'lib/settings_view.dart').read_text().split('const SettingsSection')[0]
entries = re.findall(r"\s+\w+\(\s*'([^']+)',\s*Icons\.\w+,\s*'([^']+)',\s*((?:'[^']+'\s*)+),?\s*\)", source)
assert len(entries) == 9
for relative in (
    'android-native/app/src/main/kotlin/com/auralis/siam/nativeapp/NativeActivity.kt',
    'windows-native/LibraryWindow.cs',
    'macos-native/AuralisApp.swift',
):
    native = (root / relative).read_text()
    for title, desc, fragments in entries:
        keywords = ''.join(re.findall(r"'([^']+)'", fragments))
        assert all(f'"{value}"' in native for value in (title, desc, keywords)), (relative, title)
print('All nine directory entries match on Android, Windows and macOS.')
