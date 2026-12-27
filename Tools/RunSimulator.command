#!/bin/zsh
# Double-click in Finder, or run this file in a terminal.
set -euo pipefail
cd "${0:A:h}/.."
if ! xcrun --find xcodebuild >/dev/null 2>&1; then
  echo "请先安装 Xcode 并选择 Xcode Command Line Tools。"
  exit 1
fi

# Prefer a running Apple TV. Never change the state of iOS or watchOS simulators.
tv_id=$(xcrun simctl list devices available -j | /usr/bin/python3 -c '
import sys,json
devices=json.load(sys.stdin)["devices"]
choices=[d for key, group in devices.items() if ".tvOS-" in key and int(key.split(".tvOS-")[1].split("-")[0]) >= 17
         for d in group if "Apple-TV" in d.get("deviceTypeIdentifier","")]
choices.sort(key=lambda d:(d["state"]!="Booted", "浮映" not in d["name"], "1080p" not in d["name"]))
print(choices[0]["udid"] if choices else "")
')
if [[ -z "$tv_id" ]]; then
  echo "在 Xcode 的 Settings → Components 中安装 tvOS 模拟器，并创建一台 Apple TV。"
  exit 1
fi

build_dir="$PWD/.build/TVSimulator"
xcodebuild -quiet -project Floating.xcodeproj -scheme Floating -configuration Debug \
  -destination "platform=tvOS Simulator,id=$tv_id" -derivedDataPath "$build_dir" build
xcrun simctl bootstatus "$tv_id" -b
xcrun simctl install "$tv_id" "$build_dir/Build/Products/Debug-appletvsimulator/Floating.app"
xcrun simctl launch --terminate-running-process "$tv_id" com.longbo.Floating
developer=$(xcode-select -p)
if [[ -d "$developer/../Applications/DeviceHub.app" ]]; then
  open -a "$developer/../Applications/DeviceHub.app" "devices://device/open?id=$tv_id"
else
  open "$developer/Applications/Simulator.app" --args -CurrentDeviceUDID "$tv_id"
fi
