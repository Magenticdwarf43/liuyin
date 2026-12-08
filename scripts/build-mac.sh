#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift build -c release --product Liuyin --scratch-path .build/native
task_binary_dir="$(swift build -c release --product Liuyin --scratch-path .build/native --show-bin-path)"
task_app_path="$PWD/build/流音.app"
mkdir -p "$task_app_path/Contents/MacOS"
mkdir -p "$task_app_path/Contents/Resources"
cp "$task_binary_dir/Liuyin" "$task_app_path/Contents/MacOS/Liuyin"
cp Config/AppIcon.icns "$task_app_path/Contents/Resources/AppIcon.icns"
python3 - "$task_app_path" <<'PY'
import pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
with open('Config/Info.plist', 'rb') as source:
    info = plistlib.load(source)
info['CFBundleExecutable'] = 'Liuyin'
info['CFBundleIdentifier'] = 'com.local.BiliAudio'
with (app / 'Contents/Info.plist').open('wb') as output:
    plistlib.dump(info, output)
assert (app / 'Contents/MacOS/Liuyin').is_file()
assert (app / 'Contents/Resources/AppIcon.icns').is_file()
PY
codesign --force --sign - --identifier com.local.BiliAudio "$task_app_path"
printf '%s\n' "$task_app_path"
