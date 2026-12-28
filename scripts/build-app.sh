#!/bin/bash
# 编译并组装 dist/译条.app（可用 YITIAO_DIST 换目录）。不安装，也不启动。
set -euo pipefail
cd "$(dirname "$0")/.."

scratch="${YITIAO_SCRATCH:-.build-app}"
dist="${YITIAO_DIST:-dist}"
app="$dist/译条.app"
build=(swift build -c release --scratch-path "$scratch" --product YiTiaoApp)

echo "==> 编译"
"${build[@]}"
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
{ echo "译条"; echo; cat LICENSE; printf '\n\nKeyboardShortcuts\n\n'; cat "$scratch/checkouts/KeyboardShortcuts/license"; } > "$contents/Resources/Licenses.txt"
plutil -lint -s "$contents/Info.plist"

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
codesign --force --options runtime --timestamp=none --sign "$identity" "$stage/译条.app"
codesign --verify --strict --verbose=2 "$stage/译条.app"

rm -rf "$app"
mv "$stage/译条.app" "$app"

echo "==> 完成：$PWD/$app"
if [[ "$identity" == "-" ]]; then
  echo "提醒：重新编译后可能要重新授权。先跑一次 scripts/create-signing-identity.sh 就不用了。如果系统设置里已经打开却不起作用，先把译条从列表里删掉再添加。"
fi
if pgrep -xq YiTiao; then echo "提醒：译条正在运行，退出后重新打开才会用上新版本。"; fi
