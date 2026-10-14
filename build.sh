#!/bin/zsh
set -euo pipefail
task_root=${0:A:h}
cd "$task_root"
app_dir="$task_root/build/RemoteControl.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources/Web" "$task_root/build/module-cache"
/usr/bin/swiftc -swift-version 5 -O -module-cache-path "$task_root/build/module-cache" \
  Sources/HTTP.swift Sources/Chrome.swift Sources/Player.swift Sources/API.swift Sources/main.swift \
  -o "$app_dir/Contents/MacOS/RemoteControl"
cp Resources/Info.plist "$app_dir/Contents/Info.plist"
cp Resources/youtube.js "$app_dir/Contents/Resources/youtube.js"
cp Web/* "$app_dir/Contents/Resources/Web/"
/usr/bin/codesign --force --sign - --identifier local.aleksandr.remotecontrol "$app_dir"
print "Собрано: $app_dir"

