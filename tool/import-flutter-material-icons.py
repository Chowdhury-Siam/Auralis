#!/usr/bin/env python3
"""Copy the exact MaterialIcons font and application glyph mapping from the local Flutter SDK."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("flutter_root", help="SDK root or auto to discover the SDK on PATH")
parser.add_argument("output", type=Path)
parser.add_argument("--expected-version")
args = parser.parse_args()
if args.flutter_root == "auto":
    candidates = []
    if os.environ.get("FLUTTER_ROOT"):
        candidates.append(Path(os.environ["FLUTTER_ROOT"]))
    for name in ("flutter", "flutter.bat"):
        executable = shutil.which(name)
        if executable:
            candidates.append(Path(executable).resolve().parent.parent)
    root = next((p for p in candidates if (p / "packages/flutter/lib/src/material/icons.dart").is_file()), None)
    if root is None:
        parser.error("Could not locate the Flutter SDK on PATH or FLUTTER_ROOT")
else:
    root = Path(args.flutter_root)
if args.expected_version:
    version_file = root / "bin/cache/flutter.version.json"
    if version_file.is_file():
        version = json.loads(version_file.read_text(encoding="utf-8")).get("frameworkVersion")
    else:
        version = (root / "version").read_text(encoding="utf-8").strip()
    if version != args.expected_version:
        parser.error(f"Expected Flutter {args.expected_version}, found {version}")
framework = root / "packages/flutter/lib/src/material/icons.dart"
font_dir = root / "bin/cache/artifacts/material_fonts"
font = font_dir / "MaterialIcons-Regular.otf"
icons = dict(re.findall(r"static const IconData\s+(\w+)\s*=\s*IconData\(\s*(0x[0-9a-fA-F]+)", framework.read_text(encoding="utf-8")))
mapping = {
    "Back": "arrow_back_rounded", "arrow.left": "arrow_back_rounded",
    "Browse": "explore_outlined", "Chevron": "chevron_right_rounded",
    "chevron.right": "chevron_right_rounded", "Down": "keyboard_arrow_down_rounded",
    "chevron.down": "keyboard_arrow_down_rounded", "Home": "home_rounded",
    "Library": "library_music_rounded", "Video": "video_library_rounded",
    "More": "more_vert_rounded", "Next": "skip_next_rounded", "Pause": "pause_rounded",
    "Play": "play_arrow_rounded", "Previous": "skip_previous_rounded",
    "Settings": "settings_rounded", "Shuffle": "shuffle_rounded", "Wave": "graphic_eq_rounded",
    "About & updates": "info_outline_rounded", "info.circle": "info_outline_rounded",
    "Accounts & sync": "manage_accounts_outlined", "person.crop.circle": "manage_accounts_outlined",
    "Appearance & startup": "palette_rounded", "paintpalette": "palette_rounded",
    "Lyrics & translation": "lyrics_rounded", "captions.bubble": "lyrics_rounded",
    "Music playback": "graphic_eq_rounded", "waveform": "graphic_eq_rounded",
    "Listen Together": "groups_rounded", "person.3.fill": "groups_rounded",
    "Search": "search_rounded", "magnifyingglass": "search_rounded",
    "Library order": "sort_rounded", "line.3.horizontal.decrease": "sort_rounded",
    "Storage & backup": "storage_rounded", "internaldrive": "storage_rounded",
    "Video player": "movie_outlined", "film": "movie_outlined",
    "animation": "animation_rounded", "headphones": "headphones_rounded",
    "chart.bar": "bar_chart_rounded", "externaldrive": "backup_outlined",
    "doc.text": "description_outlined", "arrow.clockwise": "refresh_rounded",
    "key": "key_rounded", "trash": "delete_outline_rounded",
    "photo": "image_outlined", "paperplane": "send_rounded",
}
# Direct Dart names allow new native components to refer to the exact Flutter glyph.
mapping.update({name: name for name in icons})
mapping.update({
    "native_back":"arrow_back_rounded","native_browse":"explore_outlined","native_chevron":"chevron_right_rounded",
    "native_down":"keyboard_arrow_down_rounded","native_home":"home_rounded","native_library_music":"library_music_rounded",
    "native_library_video":"video_library_rounded","native_more":"more_vert_rounded","native_next":"skip_next_rounded",
    "native_pause":"pause_rounded","native_play":"play_arrow_rounded","native_previous":"skip_previous_rounded",
    "native_settings":"tune_rounded","native_shuffle":"shuffle_rounded","native_wave":"graphic_eq_rounded",
    "native_pref_about":"info_outline_rounded","native_pref_accounts":"manage_accounts_outlined",
    "native_pref_appearance":"palette_rounded","native_pref_lyrics":"lyrics_rounded","native_pref_music":"graphic_eq_rounded",
    "native_pref_room":"groups_rounded","native_pref_search":"search_rounded","native_pref_sort":"sort_rounded",
    "native_pref_storage":"storage_rounded","native_pref_video":"movie_outlined",
})
mapping["Settings"]="tune_rounded"
missing = sorted(set(mapping.values()) - icons.keys())
if missing:
    parser.error("Missing Flutter icons: " + ", ".join(missing))
license_candidates = [font_dir / "LICENSE", font_dir / "LICENSE.txt",
                      Path(__file__).resolve().parents[1] / "macos-native/fonts/LICENSE.txt"]
license_file = next((p for p in license_candidates if p.is_file()), None)
if not font.is_file() or license_file is None:
    parser.error("Flutter MaterialIcons font or license is not present in the local SDK")
with font.open("rb") as stream:
    if stream.read(4) not in (b"OTTO", b"\x00\x01\x00\x00"):
        parser.error("MaterialIcons is not an OpenType or TrueType font")
args.output.mkdir(parents=True, exist_ok=True)
shutil.copyfile(font, args.output / font.name)
shutil.copyfile(license_file, args.output / "LICENSE.txt")
(args.output / "NOTICE.txt").write_text("Material Icons by Google; distributed with Flutter. Licensed under the Apache License, Version 2.0.\n")
(args.output / "glyphs.json").write_text(json.dumps({key: int(icons[name], 16) for key, name in mapping.items()}, sort_keys=True, indent=2) + "\n")
