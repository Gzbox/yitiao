#!/bin/bash
# 打安装包和更新清单：dist-release/YiTiao-<版本>.dmg 和 appcast.xml。只生成文件，不发布。
# 用法：make-release.sh <更新说明.md>。发布时两个文件都要传到同一个 GitHub Release，标签写 v<版本>。
# 更新清单要用钥匙串里的私钥签名，账户名 yitiao，第一次用 Sparkle 的 generate_keys --account yitiao 生成。
set -euo pipefail
cd "$(dirname "$0")/.."

notes="${1:?用法：make-release.sh <更新说明.md>}"
[[ -f "$notes" ]] || { echo "没有这个文件：$notes" >&2; exit 1; }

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

echo "==> 更新清单"
tools="${YITIAO_SCRATCH:-.build-app}/artifacts/sparkle/Sparkle/bin"
if [[ "$("$tools/generate_keys" --account yitiao -p)" != "$(plutil -extract SUPublicEDKey raw "$app/Contents/Info.plist")" ]]; then
  echo "钥匙串里的私钥和译条里的公钥对不上，签出来的更新装不上" >&2
  exit 1
fi
mkdir "$stage/updates"
cp "$dmg" "$stage/updates/"
cp "$notes" "$stage/updates/YiTiao-$version.md"
"$tools/generate_appcast" --account yitiao --embed-release-notes \
  --download-url-prefix "https://github.com/Gzbox/yitiao/releases/download/v$version/" \
  --link "https://github.com/Gzbox/yitiao" "$stage/updates"
cp "$stage/updates/appcast.xml" "$out/appcast.xml"
grep -q 'sparkle:edSignature=' "$out/appcast.xml"

echo "==> 安装包：$PWD/$dmg"
shasum -a 256 "$dmg" | cut -d ' ' -f 1
