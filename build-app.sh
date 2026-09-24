#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h}
output_dir="$project_dir/outputs"
app_dir="$output_dir/Codex 额度.app"

cd "$project_dir"
swift test
# 同时构建 Apple Silicon (arm64) 与 Intel (x86_64) 两种架构，
# 生成 universal binary，使任意 Mac 都能运行。
swift build -c release --arch arm64 --arch x86_64

# universal 构建的产物路径随 SwiftPM 版本变化，按存在顺序挑选：
# 新版 SwiftPM (6.x) 为 out/Products/Release，旧版为 apple/Products/Release；
# 单架构构建为 release/。必须选真正的 universal 产物，避免误用陈旧缓存。
for candidate in \
    "$project_dir/.build/out/Products/Release/CodexQuota" \
    "$project_dir/.build/apple/Products/Release/CodexQuota" \
    "$project_dir/.build/release/CodexQuota"; do
    if [[ -f "$candidate" ]]; then
        binary_path="$candidate"
        break
    fi
done
if [[ -z "${binary_path:-}" ]]; then
    echo "未找到 release 构建产物" >&2
    exit 1
fi

# Recreate only this script's generated application bundle.
if [[ -d "$app_dir" ]]; then
    /bin/rm -rf "$app_dir"
fi
mkdir -p "$app_dir/Contents/MacOS"
cp "$binary_path" "$app_dir/Contents/MacOS/CodexQuota"
mkdir -p "$app_dir/Contents/Resources"
cp "$project_dir/Resources/Info.plist" "$app_dir/Contents/Info.plist"
cp "$project_dir/Resources/AppIcon.icns" "$app_dir/Contents/Resources/AppIcon.icns"

# 将实际构建来源写进应用包。设置页会显示该提交号，便于确认当前运行的是否是最新构建。
git_revision=$(git rev-parse --short=12 HEAD 2>/dev/null || printf 'unknown')
build_date=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
/usr/libexec/PlistBuddy -c "Add :CodexGitRevision string $git_revision" "$app_dir/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CodexBuildDate string $build_date" "$app_dir/Contents/Info.plist"
chmod 755 "$app_dir/Contents/MacOS/CodexQuota"

xattr -cr "$app_dir"
codesign --force --deep --sign - "$app_dir"
echo "$app_dir"
