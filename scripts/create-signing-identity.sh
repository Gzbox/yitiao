#!/bin/bash
# 生成一个只在本机用的签名证书，放进登录钥匙串。只需要跑一次。
# 有了它，每次编译出来的译条在系统看来是同一个程序，不用反复授权。
# 不把它设为受信任：它只用来认出译条，不影响系统对别的软件的判断。
set -euo pipefail

name="YiTiao Local Signing"
if security find-identity -p codesigning | grep -qF "\"$name\""; then
  echo "已经有了，不用再建。"
  exit 0
fi

umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/cert.conf" <<CONF
[req]
distinguished_name = subject
x509_extensions = signing
prompt = no
[subject]
CN = $name
[signing]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
  -config "$work/cert.conf" -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
# 口令只保护这个马上就删的临时文件。
/usr/bin/openssl rand -hex 24 > "$work/pass"
/usr/bin/openssl pkcs12 -export -name "$name" -inkey "$work/key.pem" -in "$work/cert.pem" \
  -out "$work/identity.p12" -passout "file:$work/pass"
# -x：私钥导入后不能再导出。-T：只有 codesign 能用。
security import "$work/identity.p12" -k "$(security login-keychain | tr -d ' "')" -f pkcs12 \
  -P "$(cat "$work/pass")" -x -T /usr/bin/codesign
echo "已建好“${name}”。第一次签名时如果弹窗，输入开机密码并点“始终允许”。"
echo "不想要了：打开“钥匙串访问”，在“登录”里删掉它。"
