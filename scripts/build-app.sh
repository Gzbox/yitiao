#!/bin/bash
# 编译并组装 dist/译条.app（可用 YITIAO_DIST 换目录）。不安装，也不启动。
set -euo pipefail
cd "$(dirname "$0")/.."

scratch="${YITIAO_SCRATCH:-.build-app}"
dist="${YITIAO_DIST:-dist}"
app="$dist/译条.app"
build=(swift build -c release --scratch-path "$scratch")

echo "==> 编译"
"${build[@]}" --product YiTiaoApp
"${build[@]}" --product YiTiaoUpdater
products="$("${build[@]}" --show-bin-path)"

echo "==> 组装"
mkdir -p "$dist"
# 先在旁边拼好、签好再替换，中途出错时旧的还能用。
stage="$(mktemp -d "$dist/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
contents="$stage/译条.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$products/YiTiaoApp" "$contents/MacOS/YiTiao"
# 调试信息里有编译这台电脑的用户名和路径，不能带出去。
strip -S "$contents/MacOS/YiTiao"
cp Resources/Info.plist "$contents/Info.plist"
cp Resources/AppIcon.icns "$contents/Resources/AppIcon.icns"
# 依赖库的界面文字在这里面，缺了它打开设置窗口就会崩溃。
cp -R "$products/KeyboardShortcuts_KeyboardShortcuts.bundle" "$contents/Resources/"
{ echo "译条"; echo; cat LICENSE; printf '\n\nKeyboardShortcuts\n\n'; cat "$scratch/checkouts/KeyboardShortcuts/license"; printf '\n\nSparkle\n\n'; cat "$scratch/checkouts/Sparkle/LICENSE"; } > "$contents/Resources/Licenses.txt"
plutil -lint -s "$contents/Info.plist"

# 更新助手是单独的小程序，Sparkle 只装在它里面，原因见 Sources/YiTiaoUpdater/main.swift。
updater="$contents/Helpers/译条更新.app"
mkdir -p "$updater/Contents/MacOS" "$updater/Contents/Frameworks" "$updater/Contents/Resources"
cp "$products/YiTiaoUpdater" "$updater/Contents/MacOS/"
strip -S "$updater/Contents/MacOS/YiTiaoUpdater"
cp Resources/Updater-Info.plist "$updater/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
  plutil -insert "$key" -string "$(plutil -extract "$key" raw Resources/Info.plist)" "$updater/Contents/Info.plist"
done
cp Resources/AppIcon.icns "$updater/Contents/Resources/"
sparkle="$updater/Contents/Frameworks/Sparkle.framework"
ditto "$products/Sparkle.framework" "$sparkle"
# 只有沙盒里的程序才用得上这两个服务，官方文档说可以去掉。
rm -rf "$sparkle/XPCServices" "$sparkle/Versions/B/XPCServices"
plutil -lint -s "$updater/Contents/Info.plist"

echo "==> 签名"
identity="$(security find-identity -v -p codesigning | sed -n 's/.*) \([0-9A-F]\{40\}\) "Apple Development.*/\1/p' | head -n 1)"
if [[ -n "$identity" ]]; then
  echo "使用 Apple Development 证书"
else
  # 本机自建的证书不受系统信任，所以这里不能加 -v。
  identity="$(security find-identity -p codesigning | sed -n 's/.*) \([0-9A-F]\{40\}\) "YiTiao Local Signing".*/\1/p' | head -n 1)"
  if [[ -n "$identity" ]]; then
    echo "使用本机证书"
  else
    echo "没有找到签名证书，改用临时签名"
    identity="-"
  fi
fi
# 有辅助功能权限的程序容易被借道，hardened runtime 可以挡住往里注入代码。
sign=(codesign --force --options runtime --timestamp=none --sign "$identity")
# 从里往外签，顺序照 Sparkle 官方文档。
"${sign[@]}" "$sparkle/Versions/B/Autoupdate"
"${sign[@]}" "$sparkle/Versions/B/Updater.app"
"${sign[@]}" "$sparkle"
# 只有更新助手放宽库校验：自建证书没有团队编号，不放宽就加载不了 Sparkle。它没有任何系统权限。
"${sign[@]}" --entitlements Resources/Updater.entitlements "$updater"
"${sign[@]}" "$stage/译条.app"
codesign --verify --deep --strict --verbose=2 "$stage/译条.app"

rm -rf "$app"
mv "$stage/译条.app" "$app"

echo "==> 完成：$PWD/$app"
if [[ "$identity" == "-" ]]; then
  echo "提醒：重新编译后可能要重新授权。先跑一次 scripts/create-signing-identity.sh 就不用了。如果系统设置里已经打开却不起作用，先把译条从列表里删掉再添加。"
fi
if pgrep -xq YiTiao; then echo "提醒：译条正在运行，退出后重新打开才会用上新版本。"; fi
