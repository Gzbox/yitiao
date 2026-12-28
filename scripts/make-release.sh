#!/bin/bash
# 打安装包：dist-release/YiTiao-<版本>.dmg。只生成文件，不发布。
set -euo pipefail
cd "$(dirname "$0")/.."

out="dist-release"
YITIAO_DIST="$out" ./scripts/build-app.sh
app="$out/译条.app"
if codesign -dvv "$app" 2>&1 | grep -q "Signature=adhoc"; then
  echo "没有签名证书。用临时签名发出去，别人每次更新都要重新授权。先跑 scripts/create-signing-identity.sh" >&2
  exit 1
fi
if LC_ALL=C grep -rlaF -e "$HOME" -e "$(id -un)" "$app"; then
  echo "上面的文件里有这台电脑的用户名，不能发出去" >&2
  exit 1
fi

version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
dmg="$out/YiTiao-$version.dmg"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp -R "$app" "$stage/"
ln -s /Applications "$stage/应用程序"
cp Resources/第一次打开请看.txt "$stage/"
hdiutil create -quiet -volname "译条" -srcfolder "$stage" -format UDZO -ov "$dmg"
hdiutil verify -quiet "$dmg"
echo "==> 安装包：$PWD/$dmg"
shasum -a 256 "$dmg" | cut -d ' ' -f 1
