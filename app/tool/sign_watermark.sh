#!/usr/bin/env bash
# =====================================================================
#  ArchoeraMvsync 防伪签名 —— 生成/使用离线私钥，对规范负载签名，
#  输出可粘贴进 app/lib/app/watermark.dart 的常量。
#
#  私钥默认位置：$HOME/.config/archoera/watermark_ec_priv.pem（勿入库、离线备份）。
#  公钥可随仓库发布（app/tool/watermark_pub.pem），供第三方独立验证。
#
#  用法：bash app/tool/sign_watermark.sh
# =====================================================================
set -euo pipefail

# 安全护栏：本脚本会打印私钥材料（供你配置 CI Secret），**禁止在 CI/公共日志中运行**。
if [ -n "${CI:-}" ]; then
  echo "refusing to run sign_watermark.sh in CI (it prints private key material), rotate keys locally" >&2
  exit 1
fi

KEYDIR="${ARCHOERA_WM_KEYDIR:-$HOME/.config/archoera}"
PRIV="$KEYDIR/watermark_ec_priv.pem"
PAYLOAD="${ARCHOERA_WM_PAYLOAD:-ARCHOERA DESIGNED|ArchoeraMvsync|BetaStudio2|AGPL-3.0-or-later}"

mkdir -p "$KEYDIR"
if [ ! -f "$PRIV" ]; then
  echo "[watermark] generated new ECDSA P-256 private key: ${PRIV} (back it up offline, never commit)"
  openssl ecparam -name prime256v1 -genkey -noout -out "$PRIV"
  chmod 600 "$PRIV"
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
printf '%s' "$PAYLOAD" > "$TMP/payload.bin"
openssl dgst -sha256 -sign "$PRIV" -out "$TMP/sig.der" "$TMP/payload.bin"

PUBHEX="$(openssl ec -in "$PRIV" -pubout -conv_form uncompressed -outform DER 2>/dev/null \
  | tail -c 65 | xxd -p -c 200)"
SIGHEX="$(xxd -p -c 400 "$TMP/sig.der")"

echo
echo "update the following constants in app/lib/app/watermark.dart:"
echo "  archoeraWatermarkPayload  = '$PAYLOAD'"
echo "  archoeraWatermarkPubKeyHex = '$PUBHEX'"
echo "  archoeraWatermarkSigDerHex = '$SIGHEX'"

# CI 发布签名用的私钥（切勿公开、切勿入库）。推荐存成 GitHub Environment Secret：
#   ARCHOERA_WM_KEY1_PEM = 整个 PEM 文件内容
echo
echo "warning: private key material (only for the CI environment secret, never print it to public logs):"
echo "  ARCHOERA_WM_KEY1_PEM = <full contents of $PRIV>"
echo
echo -n "openssl self-check: "
openssl dgst -sha256 -verify <(openssl ec -in "$PRIV" -pubout 2>/dev/null) \
  -signature "$TMP/sig.der" "$TMP/payload.bin"
