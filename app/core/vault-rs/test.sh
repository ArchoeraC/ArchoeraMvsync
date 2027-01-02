#!/usr/bin/env bash
# vault（凭据保险库）冒烟测试：对 NativeAOT 产物做端到端验证。
#
# 支持的容器/模式：
#   - LEGACY 'C'（crypto 传统单因子）：init-crypto / init-file（file 后端）
#   - 'S'（slots）：init-m1（仅口令）/ init-m2a（口令+设备+恢复码）/ init-m2b（仅设备）
#
# 覆盖（serve 会话协议，credential-vault-plan §3.7/§3.8）：
#   1. init-crypto（'C'）全链路：serve set/get/delete/quit + 磁盘无明文 +
#      后端不配对（SHARE_BACKEND_MISMATCH）+ 篡改（SHARE_MISMATCH）+ destroy
#   2. init-file（--key-stdin）文件密钥模式 + 缺 secret.key → SHARE_MISSING + destroy
#   3. slots M1：init/status/serve/无明文/trailer 篡改/条目篡改/KDF 下界/.bak/destroy
#   4. slots M2a：init/status/device.key 0600/口令+设备解锁/错误口令/缺 device.key →
#      NEED_RECOVERY/恢复码/归一化/篡改/destroy
#   5. slots M2b：init/status/3 字段解锁/缺 device.key
#   6. 独立运行拒绝（父进程 exe 绑定）+ dev 布局放行
#   7. seccomp 自保护（过滤器生效 + AF_INET socket → SIGSYS；AF_UNIX 放行）
#   8. Argon2id 自检（RFC 9106 向量）
#   9. 用户可选 Argon2id 强度：init-m1/--kdf-* + set-kdf 重键（不丢数据）+
#      越界拒绝 + crypto 不支持 + m2a（含缺 device.key → NEED_RECOVERY）
#
# 说明：使用测试构建 build/archoera-vault-test（VAULT_TESTING 条件编译，与生产
# 唯一区别是构建标记为 TEST，存储行为完全一致）——headless CI 无 D-Bus Secret
# Service，故经 ARCHOERA_VAULT_BACKEND=file 选择**生产 FileStore**（文件密钥模式，
# 密钥落 secret.key）；真实平台存储（DPAPI/Keychain/libsecret）须在对应平台手动验证。
set -euo pipefail
cd "$(dirname "$0")"

VAULT="build/archoera-vault-test"
[ -x "$VAULT" ] || { echo "missing test artifacts, run ./build-test.sh first" >&2; exit 1; }

# 条件编译自检：测试产物须为 TEST 标记（非生产 PROD）——确保 build-test.sh 的
# VAULT_TESTING 生效；生产 build.sh 产物不含明文存储分支。
case "$("$VAULT" --version)" in
  ARCHOERA-VAULT-TEST-*) : ;;
  *) echo "unexpected test artifact marker (not TEST), rerun ./build-test.sh" >&2; exit 1;;
esac

# headless 统一选择生产文件密钥后端（等价 init-file；无 D-Bus Secret Service）
export ARCHOERA_VAULT_BACKEND=file
DATA="$(mktemp -d)"       # crypto ('C')
DATA_FILE="$(mktemp -d)"  # init-file（file 后端）
DATA_M1="$(mktemp -d)"    # slots m1
DATA_M2A="$(mktemp -d)"   # slots m2a
DATA_M2B="$(mktemp -d)"   # slots m2b
DATA_PKG="$(mktemp -d)"   # 打包布局（父进程绑定）
DATA_KDF="$(mktemp -d)"   # slots m1：用户可选 KDF 强度 + set-kdf 重键
DATA_KDF2A="$(mktemp -d)" # slots m2a：KDF 强度 + 重键
DATA_KDFCR="$(mktemp -d)" # crypto：set-kdf 应不支持
DATA_PLAIN="$(mktemp -d)" # plain：显式明文模式
trap 'rm -rf "$DATA" "$DATA_FILE" "$DATA_M1" "$DATA_M2A" "$DATA_M2B" "$DATA_PKG" \
  "$DATA_KDF" "$DATA_KDF2A" "$DATA_KDFCR" "$DATA_PLAIN"' EXIT

PASS="S3cr3t-P@ssword-酷狗"
B64=$(printf '%s' "$PASS" | base64 -w0)
UID1="kugou:session"
UID2="netease:cookie"

fail() { echo "✗ FAIL: $*" >&2; exit 1; }
pass() { echo "✓ $*"; }

# vault 命令错误时退出码为 1，pipefail 下会污染管道状态；这里吞掉退出码，
# 仅以 stdout 内容为准（err/ok 前缀由调用方断言）。
run() { "$VAULT" "$@" 2>&1 || true; }

# 就地改写 crypto vault 文件头 backend 指纹（等长；长度不符即失败，防字段错位）。
rewrite_backend() {  # <vault> <old> <new>
  python3 - "$1" "$2" "$3" <<'PY'
import sys
p = sys.argv[1]; old = sys.argv[2].encode(); new = sys.argv[3].encode()
assert len(old) == len(new), "backend names must have equal length (keeps the file layout)"
b = bytearray(open(p, 'rb').read())
assert b[:4] == b'AVLT' and b[4] == ord('C'), "not a crypto header"
blen = b[40]
assert bytes(b[41:41 + blen]) == old, "current backend fingerprint %r != %r" % (bytes(b[41:41 + blen]), old)
b[41:41 + blen] = new
open(p, 'wb').write(bytes(b))
PY
}

# ════════════════════════════════════════════════════════════════════
# 1. LEGACY crypto（'C'）：init-crypto → serve 全链路 → 无明文 → 篡改 → destroy
# ════════════════════════════════════════════════════════════════════
OUT=$(run init-crypto "$DATA") || true
case "$OUT" in
  ok\ *) [ -n "${OUT#ok }" ] || fail "init-crypto should return a non-empty anchor";;
  *) fail "init-crypto failed: $OUT";;
esac
[ -f "$DATA/credentials.vault" ] || fail "init-crypto should create credentials.vault"
python3 - "$DATA/credentials.vault" <<'PY' || fail "'C' marker header check failed"
import sys
d = open(sys.argv[1], 'rb').read()
assert d[:4] == b'AVLT', "magic mismatch"
assert d[4] == ord('C'), "expected marker 'C' (LEGACY crypto), got %d" % d[4]
assert d[8:40] == bytes(32), "LEGACY key_vault must be a 32-byte zero placeholder (no key material)"
blen = d[40]
assert d[41:41 + blen] == b'file', "backend fingerprint must be file: %r" % d[41:41 + blen]
print("ok")
PY
run status "$DATA" | grep -q '"mode":"crypto"' || fail "crypto status should be mode=crypto"
pass "init-crypto: 'C' marker header (zero key_vault placeholder + backend fingerprint) + status mode=crypto"

# serve 全链路：免密 3 字段握手 → set/get/delete/quit（按文件头自动 FileStore）
python3 - "$VAULT" "$DATA" "$B64" "$UID1" "$UID2" <<'PY' || fail "crypto serve flow failed"
import base64, hashlib, hmac, os, subprocess, sys
vault, data, b64, uid1, uid2 = sys.argv[1:6]
env = dict(os.environ)
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)

def cmd(line, payload=None):
    if payload is None:
        p.stdin.write((line + "\n").encode())
    else:
        p.stdin.write((line + "\n" + payload + "\n").encode())
    p.stdin.flush()
    return p.stdout.readline().decode().rstrip("\n")

# crypto 免密握手：3 字段（H=32B / C=16B），应答含锚点 + HMAC + 构建标记
h, c = os.urandom(32), os.urandom(16)
resp = cmd("handshake %s %s" % (
    base64.b64encode(h).decode(), base64.b64encode(c).decode()))
parts = resp.split(" ")
assert parts[:2] == ["ok", "handshake"], "unexpected handshake response: %r" % resp
assert len(base64.b64decode(parts[2])) == 16, "anchor must be 16 bytes"
assert base64.b64decode(parts[3]) == hmac.new(h, c, hashlib.sha256).digest(), "hmac verify failed"
assert parts[4].startswith("ARCHOERA-VAULT-TEST"), "handshake must report the TEST build marker: %r" % resp

assert cmd("set %s" % uid1, b64) == "ok", "set failed"
assert cmd("get %s" % uid1).split(" ", 1)[1] == b64, "get read-back mismatch"
assert cmd("set %s" % uid2, base64.b64encode(b"another-secret").decode()) == "ok"
assert cmd("delete %s" % uid2) == "ok true", "delete failed"
assert cmd("get %s" % uid2) == "ok null", "entry must be gone after delete"
assert cmd("quit") == "ok", "quit failed"
p.wait(timeout=5)
assert p.returncode == 0, "must exit cleanly after quit, got %r" % p.returncode
print("ok")
PY
pass "crypto serve full flow (passwordless handshake HMAC + set/get/delete/quit)"

# 磁盘无明文（vault 文件与份额/密钥文件均不含明文串）
if grep -rq "$PASS" "$DATA" 2>/dev/null; then fail "plaintext found on disk"; fi
pass "crypto: no plaintext on disk (neither vault nor secret.key contains the plaintext string)"

# 后端不配对：改写文件头 backend（file→otth）→ SHARE_BACKEND_MISMATCH
python3 - "$VAULT" "$DATA" <<'PY' || fail "the matching backend should unlock successfully"
import base64, os, subprocess, sys
vault, data = sys.argv[1:3]
env = dict(os.environ)
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
p.stdin.write(("handshake %s %s\n" % (
    base64.b64encode(os.urandom(32)).decode(),
    base64.b64encode(os.urandom(16)).decode())).encode())
p.stdin.flush()
resp = p.stdout.readline().decode().rstrip("\n")
assert resp.startswith("ok handshake"), "matching backend must unlock: %r" % resp
p.stdin.close(); p.wait(timeout=5)
print("ok")
PY
rewrite_backend "$DATA/credentials.vault" file otth
python3 - "$VAULT" "$DATA" <<'PY' || fail "a mismatched backend should report SHARE_BACKEND_MISMATCH"
import base64, os, subprocess, sys
vault, data = sys.argv[1:3]
env = dict(os.environ)
# 工厂按文件头分发：异名后端不再匹配 FileStore → 平台后端（Linux libsecret）。
# 仅需构造成功即可（指纹校验发生于触碰存储之前）；补一个非空 session bus 地址，
# 防「无 D-Bus」在构造期提前抛 SecretStoreUnavailable（免真实 keyring 依赖）。
env.setdefault("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent/archoera-vault-test")
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
p.stdin.write(("handshake %s %s\n" % (
    base64.b64encode(os.urandom(32)).decode(),
    base64.b64encode(os.urandom(16)).decode())).encode())
p.stdin.flush()
resp = p.stdout.readline().decode().rstrip("\n")
assert resp.startswith("err SHARE_BACKEND_MISMATCH"), "expected SHARE_BACKEND_MISMATCH: %r" % resp
p.stdin.close(); p.wait(timeout=5)
print("ok")
PY
rewrite_backend "$DATA/credentials.vault" otth file
pass "crypto backend mismatch (file->otth -> SHARE_BACKEND_MISMATCH; matches again after restore)"

# 篡改份额文件 secret.key（替换为随机 32B）→ 与 vault 不配对 → 回读锚点 GCM 失败 → SHARE_MISMATCH
python3 - "$DATA" <<'PY' || fail "tamper script failed"
import os, sys
open(os.path.join(sys.argv[1], "secret.key"), "wb").write(os.urandom(32))
PY
python3 - "$VAULT" "$DATA" <<'PY' || fail "tampered share should fail authentication"
import base64, os, subprocess, sys
vault, data = sys.argv[1:3]
env = dict(os.environ)
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
p.stdin.write(("handshake %s %s\n" % (
    base64.b64encode(os.urandom(32)).decode(),
    base64.b64encode(os.urandom(16)).decode())).encode())
p.stdin.flush()
resp = p.stdout.readline().decode().rstrip("\n")
assert resp.startswith("err SHARE_MISMATCH"), "tampered share must give SHARE_MISMATCH: %r" % resp
p.stdin.close(); p.wait(timeout=5)
print("ok")
PY
pass "crypto tampered ciphertext rejected by GCM authentication (SHARE_MISMATCH)"

run destroy "$DATA" | grep -q '^ok$' || fail "crypto destroy failed"
run status "$DATA" | grep -q '"initialized":false' || fail "vault should be uninitialized after destroy"
[ ! -f "$DATA/credentials.vault" ] || fail "vault file should be deleted after destroy"
[ ! -f "$DATA/secret.key" ] || fail "secret.key should be deleted after destroy"
pass "crypto destroy wipes everything (share + vault file)"

# ════════════════════════════════════════════════════════════════════
# 2. 文件密钥模式（init-file --key-stdin）：file 后端 + 缺 secret.key → SHARE_MISSING
# ════════════════════════════════════════════════════════════════════
KEYHEX=$(python3 -c "import secrets;print(secrets.token_hex(32))")
OUT=$(printf '%s\n' "$KEYHEX" | "$VAULT" init-file "$DATA_FILE" --key-stdin 2>&1) || true
case "$OUT" in ok\ *) : ;; *) fail "init-file with a stdin key failed: $OUT";; esac
[ -f "$DATA_FILE/credentials.vault" ] || fail "init-file should create credentials.vault"
[ -f "$DATA_FILE/secret.key" ] || fail "init-file should create secret.key"
[ "$(stat -c %a "$DATA_FILE/secret.key")" = "600" ] || fail "secret.key permissions should be 0600"

# stdin 注入的 K 位于 ShareBundle.share 字段 [6:38)；serve 用该 K 解锁并往返
python3 - "$VAULT" "$DATA_FILE" "$KEYHEX" "$B64" "$UID1" <<'PY' || fail "the key injected via stdin should unlock"
import base64, hashlib, hmac, os, subprocess, sys
vault, data, keyhex, b64, uid1 = sys.argv[1:6]
raw = open(os.path.join(data, "secret.key"), "rb").read()
assert raw[:4] == b"ASTB", "secret.key must be a ShareBundle: %r" % raw[:4]
assert raw[6:38].hex() == keyhex, "ShareBundle must embed the K injected via stdin"
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)

def cmd(line, payload=None):
    if payload is None:
        p.stdin.write((line + "\n").encode())
    else:
        p.stdin.write((line + "\n" + payload + "\n").encode())
    p.stdin.flush()
    return p.stdout.readline().decode().rstrip("\n")

h, c = os.urandom(32), os.urandom(16)
resp = cmd("handshake %s %s" % (
    base64.b64encode(h).decode(), base64.b64encode(c).decode()))
parts = resp.split(" ")
assert parts[:2] == ["ok", "handshake"], "file mode handshake must be ok: %r" % resp
assert base64.b64decode(parts[3]) == hmac.new(h, c, hashlib.sha256).digest(), "hmac verify failed"
assert cmd("set %s" % uid1, b64) == "ok", "set failed"
assert cmd("get %s" % uid1).split(" ", 1)[1] == b64, "get read-back mismatch"
assert cmd("quit") == "ok", "quit failed"
p.wait(timeout=5)
assert p.returncode == 0, "must exit cleanly after quit, got %r" % p.returncode
print("ok")
PY
pass "init-file (--key-stdin -> K embedded in ShareBundle) + file backend serve full flow"

# 缺 secret.key → SHARE_MISSING（fail-closed，无明文窗口）
mv "$DATA_FILE/secret.key" "$DATA_FILE/secret.key.bak"
python3 - "$VAULT" "$DATA_FILE" <<'PY' || fail "the file backend without a key should report SHARE_MISSING"
import base64, os, subprocess, sys
vault, data = sys.argv[1:3]
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
p.stdin.write(("handshake %s %s\n" % (
    base64.b64encode(os.urandom(32)).decode(),
    base64.b64encode(os.urandom(16)).decode())).encode())
p.stdin.flush()
resp = p.stdout.readline().decode().rstrip("\n")
assert resp.startswith("err SHARE_MISSING"), "missing secret.key must give SHARE_MISSING: %r" % resp
p.stdin.close(); p.wait(timeout=5)
print("ok")
PY
mv "$DATA_FILE/secret.key.bak" "$DATA_FILE/secret.key"
pass "file backend missing secret.key -> SHARE_MISSING (fail-closed)"

run destroy "$DATA_FILE" | grep -q '^ok$' || fail "file destroy failed"
[ ! -f "$DATA_FILE/credentials.vault" ] || fail "destroy should delete credentials.vault"
[ ! -f "$DATA_FILE/secret.key" ] || fail "destroy should delete secret.key"
pass "file destroy wipes everything (secret.key + vault file)"

# ════════════════════════════════════════════════════════════════════
# 3. 新容器 'S'（slots，M1 仅口令）
# ════════════════════════════════════════════════════════════════════
M1PW="M1-P@ss-槽位"
OUT=$(printf '%s\n' "$M1PW" | "$VAULT" init-m1 "$DATA_M1" 2>&1) || true
case "$OUT" in ok\ *) : ;; *) fail "init-m1 failed: $OUT";; esac

python3 - "$DATA_M1" <<'PY' || fail "init-m1 file format is invalid"
import os, struct, sys
d = sys.argv[1]
b = open(os.path.join(d, "credentials.vault"), "rb").read()
assert b[:4] == b"AVLT", "unexpected magic: %r" % b[:4]
assert b[4] == ord("S"), "version must be 'S': %r" % b[4]
assert len(b) > 32 + 3 * 4, "file too short: %d" % len(b)
assert b[29] == 1, "algEnt must be 1 (AES-256-GCM): %r" % b[29]
assert b[30] == 1, "F1 must be a single slot: %r" % b[30]
assert b[31] == 1, "slot kind must be 1 (passphrase): %r" % b[31]
m, t, p = struct.unpack_from("<III", b, 32)
assert m >= 8192 and t >= 1 and p >= 1, "kdf params must meet the lower bound: m=%d t=%d p=%d" % (m, t, p)
print("ok")
PY
run status "$DATA_M1" | grep -q '"mode":"m1"' || fail "slots status should be mode=m1"
pass "init-m1 (passphrase via stdin) + status mode=m1 (magic AVLT / version 'S')"

# 原子写：init-m1 内部 GetOrCreateAuthAnchor 触发一次 re-save → 保留上一版 .bak
[ -f "$DATA_M1/credentials.vault.bak" ] || fail "a .bak of the previous revision should be kept after re-save"
cmp -s "$DATA_M1/credentials.vault" "$DATA_M1/credentials.vault.bak" && fail ".bak should differ from the current version"
pass "atomic write keeps .bak (previous revision recoverable after re-save)"

# 磁盘无明文（slots 自包含：头部 + 条目 + trailer 均不含口令/明文）
if grep -rq "$M1PW" "$DATA_M1" 2>/dev/null; then fail "M1: passphrase plaintext found on disk"; fi
if grep -rq "m1-secret" "$DATA_M1" 2>/dev/null; then fail "M1: credential plaintext found on disk"; fi
pass "M1: no plaintext on disk (neither passphrase nor credentials are stored in clear)"

cp "$DATA_M1/credentials.vault" "$DATA_M1/pristine.vault"

python3 - "$VAULT" "$DATA_M1" "$M1PW" <<'PY' || fail "slots serve flow failed"
import base64, os, struct, subprocess, sys
vault, data, pw = sys.argv[1:4]
path = os.path.join(data, "credentials.vault")
pristine = open(path, "rb").read()

def clear_lockout():
    # slots 无份额（NullSecretStore）→ 退避回退明文 vault.lockout（同口令模式）
    lk = os.path.join(data, "vault.lockout")
    if os.path.exists(lk):
        os.remove(lk)

def handshake(password):
    clear_lockout()
    p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=dict(os.environ))
    line = "handshake %s %s %s\n" % (
        base64.b64encode(os.urandom(32)).decode(),
        base64.b64encode(os.urandom(16)).decode(),
        base64.b64encode(password.encode()).decode())
    try:
        p.stdin.write(line.encode()); p.stdin.flush()
    except (BrokenPipeError, OSError):
        pass
    resp = p.stdout.readline().decode().rstrip("\n")
    return p, resp

def cmd(p, line, payload=None):
    if payload is None:
        p.stdin.write((line + "\n").encode())
    else:
        p.stdin.write((line + "\n" + payload + "\n").encode())
    p.stdin.flush()
    return p.stdout.readline().decode().rstrip("\n")

def close(p):
    try: p.stdin.close()
    except OSError: pass
    p.wait(timeout=10)

# ① 正确口令 → set/get/delete 往返；错误口令 → err（无明文）
p, resp = handshake(pw)
assert resp.startswith("ok handshake"), "correct passphrase must handshake: %r" % resp
sec = base64.b64encode(b"m1-secret").decode()
assert cmd(p, "set kugou:session", sec) == "ok", "set failed"
assert cmd(p, "get kugou:session") == "ok " + sec, "get read-back mismatch"
assert cmd(p, "delete kugou:session") == "ok true", "delete failed (tail hmac must be recomputed)"
assert cmd(p, "get kugou:session") == "ok null", "entry must be gone after delete"
assert cmd(p, "quit") == "ok", "quit failed"
p.wait(timeout=10)
assert p.returncode == 0, "must exit cleanly after quit: %r" % p.returncode

p, resp = handshake("definitely-wrong-pw")
assert resp.startswith("err"), "wrong passphrase must be rejected: %r" % resp
assert "m1-secret" not in resp, "wrong-passphrase response must not contain plaintext"
close(p)

# ② 篡改 trailer 1 字节 → 解出 K 后 HMAC 校验失败（verify-before-decrypt）
b = bytearray(pristine); b[-1] ^= 0x01; open(path, "wb").write(bytes(b))
p, resp = handshake(pw)
assert resp.startswith("err"), "tampered trailer must be rejected: %r" % resp
assert "m1-secret" not in resp, "tampered-trailer response must not contain plaintext"
close(p)

# ③ 篡改条目区 1 字节（尾部 HMAC 覆盖 header‖entries）→ 拒绝
b = bytearray(pristine); b[-40] ^= 0x01; open(path, "wb").write(bytes(b))
p, resp = handshake(pw)
assert resp.startswith("err"), "tampered entries must be rejected: %r" % resp
close(p)

# ④ KDF 下界：m=1024（offset 32，slot.kdfM）→ 加载即拒绝
b = bytearray(pristine); struct.pack_into("<I", b, 32, 1024); open(path, "wb").write(bytes(b))
p, resp = handshake(pw)
assert resp.startswith("err"), "kdf lower bound must be rejected: %r" % resp
close(p)

open(path, "wb").write(pristine)  # 复原
print("ok")
PY
pass "slots serve: correct passphrase does set/get/delete; wrong passphrase / tampered trailer / tampered entries / KDF lower bound are all rejected"

# destroy 须一并删除 vault 文件与其 .bak 备份（重置不得残留可解副本）
run destroy "$DATA_M1" >/dev/null || fail "slots destroy failed"
[ ! -f "$DATA_M1/credentials.vault" ] || fail "vault file should be deleted after destroy"
[ ! -f "$DATA_M1/credentials.vault.bak" ] || fail ".bak backup should also be deleted after destroy"
pass "slots destroy wipes everything (vault file + .bak backup)"

# ════════════════════════════════════════════════════════════════════
# 4. 'S' slots F2：m2a（口令+设备）双因子 + 恢复码
# ════════════════════════════════════════════════════════════════════
M2APW="m2a-P@ss-设备"
# ① init-m2a：口令走 stdin，返回 `ok <b64锚点> <恢复码>`；device.key 落盘 0600
M2AOUT=$(printf '%s\n' "$M2APW" | "$VAULT" init-m2a "$DATA_M2A" 2>&1) || true
case "$M2AOUT" in ok\ *) : ;; *) fail "init-m2a failed: $M2AOUT";; esac
M2ACODE=$(printf '%s\n' "$M2AOUT" | awk '{print $3}')
[ -n "$M2ACODE" ] || fail "init-m2a should print a recovery code: $M2AOUT"
# 恢复码为 Crockford Base32（32B → 52 字符 → 13 组，`-` 分隔）
printf '%s' "$M2ACODE" | grep -Eq '^([0-9A-HJKMNP-TV-Z]{4}-){12}[0-9A-HJKMNP-TV-Z]{4}$' \
  || fail "recovery code grouping/characters invalid: $M2ACODE"
[ -f "$DATA_M2A/device.key" ] || fail "init-m2a should create device.key"
[ "$(stat -c '%a' "$DATA_M2A/device.key")" = "600" ] || fail "device.key permissions should be 0600"
run status "$DATA_M2A" | grep -q '"mode":"m2a"' || fail "m2a status should be mode=m2a"

# 文件布局：slotCount=2，槽 1 kind=4（口令+设备），槽 2 kind=3（恢复）
python3 - "$DATA_M2A" <<'PY' || fail "m2a file format is invalid"
import os, struct, sys
d = sys.argv[1]
b = open(os.path.join(d, "credentials.vault"), "rb").read()
assert b[:4] == b"AVLT" and b[4] == ord("S"), "unexpected magic/version"
assert b[29] == 1, "algEnt must be 1: %r" % b[29]
assert b[30] == 2, "m2a must have 2 slots: %r" % b[30]
assert b[31] == 4, "slot 1 must be PasswordDevice(4): %r" % b[31]
m, t, p = struct.unpack_from("<III", b, 32)
assert m >= 8192 and t >= 1 and p >= 1, "password+device slot kdf must meet the lower bound"
# 槽 1 = kind(1)+m/t/p(12)+salt(16)+nonce(12)+len(2)+wrapped(48) → 槽 2 起点 122
assert b[122] == 3, "slot 2 must be Recovery(3): %r" % b[122]
rm, rt, rp = struct.unpack_from("<III", b, 123)
assert (rm, rt, rp) == (0, 0, 0), "recovery slot kdf params must be placeholder 0: %r" % ((rm, rt, rp),)
print("ok")
PY
pass "init-m2a (passphrase + device.key 0600 + recovery code) -> status mode=m2a; slot 4/3 layout correct"

# ②-⑤ m2a serve：口令/设备路径、错误口令、缺 device.key、恢复码路径、归一化、篡改
cp "$DATA_M2A/credentials.vault" "$DATA_M2A/pristine.vault"
python3 - "$VAULT" "$DATA_M2A" "$M2APW" "$M2ACODE" <<'PY' || fail "m2a serve flow failed"
import base64, os, subprocess, sys
vault, data, pw, code = sys.argv[1:5]
path = os.path.join(data, "credentials.vault")
devkey = os.path.join(data, "device.key")
pristine = open(path, "rb").read()
pristine_dev = open(devkey, "rb").read()

def clear_lockout():
    lk = os.path.join(data, "vault.lockout")
    if os.path.exists(lk): os.remove(lk)

def handshake(secret=None, label=None, drop_device=False):
    clear_lockout()
    if drop_device and os.path.exists(devkey):
        os.remove(devkey)
    p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=dict(os.environ))
    fields = [base64.b64encode(os.urandom(32)).decode(),
              base64.b64encode(os.urandom(16)).decode()]
    if secret is not None: fields.append(base64.b64encode(secret.encode()).decode())
    if label is not None: fields.append(base64.b64encode(label.encode()).decode())
    try:
        p.stdin.write(("handshake " + " ".join(fields) + "\n").encode()); p.stdin.flush()
    except (BrokenPipeError, OSError):
        pass
    resp = p.stdout.readline().decode().rstrip("\n")
    if drop_device:
        open(devkey, "wb").write(pristine_dev)   # 复原 device.key
    return p, resp

def cmd(p, line, payload=None):
    if payload is None: p.stdin.write((line + "\n").encode())
    else: p.stdin.write((line + "\n" + payload + "\n").encode())
    p.stdin.flush()
    return p.stdout.readline().decode().rstrip("\n")

def close(p):
    try: p.stdin.close()
    except OSError: pass
    p.wait(timeout=10)

# ② 正确口令 + device.key → set/get/delete 往返
p, resp = handshake(secret=pw)
assert resp.startswith("ok handshake"), "m2a correct passphrase must handshake: %r" % resp
sec = base64.b64encode(b"m2a-secret").decode()
assert cmd(p, "set kugou:session", sec) == "ok", "set failed"
assert cmd(p, "get kugou:session") == "ok " + sec, "get read-back mismatch"
assert cmd(p, "delete kugou:session") == "ok true", "delete failed"
assert cmd(p, "quit") == "ok"; p.wait(timeout=10)
assert p.returncode == 0, "must exit cleanly after quit"
open(path, "wb").write(pristine)  # 复原（后续用 pristine 做篡改基线）

# ③ 错误口令 → 拒绝（SHARE_MISMATCH，记退避）
p, resp = handshake(secret="definitely-wrong-pw")
assert resp.startswith("err") and "SHARE_MISMATCH" in resp, "m2a wrong passphrase must be rejected: %r" % resp
assert "m2a-secret" not in resp, "wrong-passphrase response must not contain plaintext"
close(p)

# ④ device.key 缺失 → 口令路径拒绝，且为 NEED_RECOVERY（非 SHARE_MISMATCH）
p, resp = handshake(secret=pw, drop_device=True)
assert resp.startswith("err") and "NEED_RECOVERY" in resp, \
    "missing device.key must give NEED_RECOVERY: %r" % resp
close(p)

# ⑤ 恢复码路径（不依赖 device.key）：正确 → set/get；错误 → 拒绝
p, resp = handshake(secret=code, label="rec", drop_device=True)
assert resp.startswith("ok handshake"), "m2a recovery code must handshake: %r" % resp
rsec = base64.b64encode(b"m2a-recovery").decode()
assert cmd(p, "set netease:cookie", rsec) == "ok", "recovery path set failed"
assert cmd(p, "get netease:cookie") == "ok " + rsec, "recovery path get mismatch"
assert cmd(p, "quit") == "ok"; p.wait(timeout=10)
open(path, "wb").write(pristine)

# ⑤b 恢复码输入归一化（小写 + 空格代替 `-`）仍可解锁
p, resp = handshake(secret=code.lower().replace("-", " "), label="rec", drop_device=True)
assert resp.startswith("ok handshake"), "normalized recovery code must handshake: %r" % resp
close(p)

# ⑤c 错误恢复码 → 拒绝
p, resp = handshake(secret="-".join(["0000"] * 13), label="rec")
assert resp.startswith("err"), "wrong recovery code must be rejected: %r" % resp
close(p)

# ⑤d 5 字段但标签未知 → 拒绝
p, resp = handshake(secret=code, label="bogus")
assert resp.startswith("err"), "unknown label must be rejected: %r" % resp
close(p)

# 六 篡改 trailer 1 字节 → 解出 K 后 HMAC 校验失败（verify-before-decrypt）
b = bytearray(pristine); b[-1] ^= 0x01; open(path, "wb").write(bytes(b))
p, resp = handshake(secret=pw)
assert resp.startswith("err"), "m2a tampered trailer must be rejected: %r" % resp
assert "m2a-secret" not in resp, "tampered response must not contain plaintext"
close(p)

open(path, "wb").write(pristine)  # 复原
print("ok")
PY
pass "m2a serve: passphrase+device set/get; wrong passphrase / missing device.key (NEED_RECOVERY) / recovery code / normalization / tampered trailer all behave correctly"

# destroy 一并删除 device.key
run destroy "$DATA_M2A" >/dev/null || fail "m2a destroy failed"
[ ! -f "$DATA_M2A/credentials.vault" ] || fail "vault file should be deleted after destroy"
[ ! -f "$DATA_M2A/credentials.vault.bak" ] || fail ".bak should also be deleted after destroy"
[ ! -f "$DATA_M2A/device.key" ] || fail "device.key should also be deleted after destroy"
pass "m2a destroy wipes everything (vault + .bak + device.key)"

# ════════════════════════════════════════════════════════════════════
# 5. 'S' slots F2：m2b（仅设备槽）
# ════════════════════════════════════════════════════════════════════
M2BOUT=$("$VAULT" init-m2b "$DATA_M2B" 2>&1) || true
case "$M2BOUT" in ok\ *) : ;; *) fail "init-m2b failed: $M2BOUT";; esac
[ -f "$DATA_M2B/device.key" ] || fail "init-m2b should create device.key"
[ "$(stat -c '%a' "$DATA_M2B/device.key")" = "600" ] || fail "m2b device.key permissions should be 0600"
run status "$DATA_M2B" | grep -q '"mode":"m2b"' || fail "m2b status should be mode=m2b"
python3 - "$DATA_M2B" <<'PY' || fail "m2b file format is invalid"
import os, struct, sys
d = sys.argv[1]
b = open(os.path.join(d, "credentials.vault"), "rb").read()
assert b[:4] == b"AVLT" and b[4] == ord("S"), "unexpected magic/version"
assert b[30] == 1, "m2b must have 1 slot: %r" % b[30]
assert b[31] == 2, "slot must be Device(2): %r" % b[31]
assert struct.unpack_from("<III", b, 32) == (0, 0, 0), "device slot kdf params must be placeholder 0"
print("ok")
PY
python3 - "$VAULT" "$DATA_M2B" <<'PY' || fail "m2b serve flow failed"
import base64, os, subprocess, sys
vault, data = sys.argv[1:3]
devkey = os.path.join(data, "device.key")
pristine_dev = open(devkey, "rb").read()

def clear_lockout():
    lk = os.path.join(data, "vault.lockout")
    if os.path.exists(lk): os.remove(lk)

def handshake(drop_device=False):
    clear_lockout()
    if drop_device and os.path.exists(devkey): os.remove(devkey)
    p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=dict(os.environ))
    line = "handshake %s %s\n" % (base64.b64encode(os.urandom(32)).decode(),
                                  base64.b64encode(os.urandom(16)).decode())
    try:
        p.stdin.write(line.encode()); p.stdin.flush()
    except (BrokenPipeError, OSError):
        pass
    resp = p.stdout.readline().decode().rstrip("\n")
    if drop_device: open(devkey, "wb").write(pristine_dev)
    return p, resp

def cmd(p, line, payload=None):
    if payload is None: p.stdin.write((line + "\n").encode())
    else: p.stdin.write((line + "\n" + payload + "\n").encode())
    p.stdin.flush(); return p.stdout.readline().decode().rstrip("\n")

# 3 字段 + device.key → set/get 往返
p, resp = handshake()
assert resp.startswith("ok handshake"), "m2b 3-field handshake must be ok: %r" % resp
sec = base64.b64encode(b"m2b-secret").decode()
assert cmd(p, "set netease:cookie", sec) == "ok", "m2b set failed"
assert cmd(p, "get netease:cookie") == "ok " + sec, "m2b get read-back mismatch"
assert cmd(p, "quit") == "ok"; p.wait(timeout=10)
assert p.returncode == 0, "m2b must exit cleanly after quit"

# 缺 device.key → 拒绝（distinct err）
p, resp = handshake(drop_device=True)
assert resp.startswith("err"), "m2b missing device.key must be rejected: %r" % resp
assert "NEED_RECOVERY" in resp or "device.key" in resp, "must report a missing device key: %r" % resp
try: p.stdin.close()
except OSError: pass
p.wait(timeout=10)
print("ok")
PY
pass "init-m2b (device slot only, 0600) -> status mode=m2b; 3-field set/get; missing device.key rejected"

# ════════════════════════════════════════════════════════════════════
# 6. 独立运行拒绝（父进程 exe 绑定）+ dev 布局放行
# ════════════════════════════════════════════════════════════════════
# 打包布局：<dir>/native/<vault> + <dir>/archoera_mvsync（预期主程序占位）。
# vault 由自身位置推导「预期主程序」路径，并经 OS 读取父进程可执行文件路径比对——
# 父进程非预期主程序（脚本/独立调用）即拒绝。dev 布局（build/）不作路径绑定，
# 故上文各 serve 用例（build/ 下运行）不受影响（dev 布局放行）。
mkdir -p "$DATA_PKG/native"
cp "$VAULT" "$DATA_PKG/native/archoera-vault-test"
cp "$VAULT" "$DATA_PKG/archoera_mvsync"   # 预期主程序占位（仅路径比对，不执行）
PKGVAULT="$DATA_PKG/native/archoera-vault-test"

# 从 python3 启动（父进程 exe=python3 ≠ $DATA_PKG/archoera_mvsync）→ 拒绝
OUT=$(python3 - "$PKGVAULT" "$DATA_M2B" <<'PY'
import subprocess, sys
vault, data = sys.argv[1:3]
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
p.stdin.write(b"handshake AAAA BBBB\n"); p.stdin.flush()
print(p.stdout.readline().decode().rstrip("\n"))
p.stdin.close(); p.wait(timeout=5)
PY
) || true
case "$OUT" in
  err*not\ the\ expected\ main\ binary*) : ;;
  *) fail "in the packaged layout an unexpected parent executable should be rejected (got: ${OUT})";;
esac
pass "standalone run rejected (packaged layout: parent exe is not the expected main binary)"

# dev 布局放行：build/ 下 serve 握手成功（上文各 serve 用例已证；此处显式再验一次）
python3 - "$VAULT" "$DATA_M2B" <<'PY' || fail "the dev layout should be allowed"
import base64, os, subprocess, sys
vault, data = sys.argv[1:3]
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
p.stdin.write(("handshake %s %s\n" % (
    base64.b64encode(os.urandom(32)).decode(),
    base64.b64encode(os.urandom(16)).decode())).encode())
p.stdin.flush()
resp = p.stdout.readline().decode().rstrip("\n")
assert resp.startswith("ok handshake"), "dev layout must be allowed: %r" % resp
p.stdin.close(); p.wait(timeout=5)
print("ok")
PY
pass "dev layout allowed (serve handshake succeeds under build/)"

# ════════════════════════════════════════════════════════════════════
# 6b. 加载器注入拒绝：LD_PRELOAD / LD_AUDIT 非空 → serve 在武装前拒绝
# ════════════════════════════════════════════════════════════════════
# Vector A：Linux 上 `LD_PRELOAD=<evil.so>` 可在动态装载期 hook vault 的 read，
# 从 stdin 握手窃取明文口令。PlatformGuard.VerifyAndArm 在武装前检查注入变量并
# 直接拒绝（Dart 侧 spawn 另有环境净化，双保险）。此处用**不存在**的 .so 路径，
# 仅验证拒绝分支（不会真正加载）；上方无注入的各 serve 用例须保持绿。
# 注入面 = **可观测的蓄意破坏**：打印 err 后以专用退出码 87 终止（自毁），
# 应用侧把 87 与信号终止同等判为 crash → exit(86) 连带主程序退出（SEC-42）。
LD_PRELOAD_RC=0
LD_PRELOAD_OUT=$(LD_PRELOAD=/nonexistent/archoera-inject-test.so \
  "$VAULT" serve "$DATA_M2B" <<<'handshake AAAA BBBB' 2>/dev/null) || LD_PRELOAD_RC=$?
case "$LD_PRELOAD_OUT" in
  err*refusing\ to\ run*) : ;;
  *) fail "a non-empty LD_PRELOAD should be rejected by the vault (got: ${LD_PRELOAD_OUT})";;
esac
[ "$LD_PRELOAD_RC" = "87" ] || fail "a deliberate sandbox breach should exit with code 87 (got ${LD_PRELOAD_RC})"
LD_AUDIT_RC=0
LD_AUDIT_OUT=$(LD_AUDIT=/nonexistent/archoera-inject-test.so \
  "$VAULT" serve "$DATA_M2B" <<<'handshake AAAA BBBB' 2>/dev/null) || LD_AUDIT_RC=$?
case "$LD_AUDIT_OUT" in
  err*refusing\ to\ run*) : ;;
  *) fail "a non-empty LD_AUDIT should be rejected by the vault (got: ${LD_AUDIT_OUT})";;
esac
[ "$LD_AUDIT_RC" = "87" ] || fail "a deliberate sandbox breach should exit with code 87 (got ${LD_AUDIT_RC})"
pass "loader injection rejected (LD_PRELOAD / LD_AUDIT -> err + exit code 87: self-destruct and take the main app down)"

# ════════════════════════════════════════════════════════════════════
# 7. seccomp 自保护：过滤器已装载 + 违例系统调用被内核 SIGSYS 终止
# ════════════════════════════════════════════════════════════════════
# 隐藏子命令 selftest-seccomp：武装进程护栏后 (a) 报告 seccomp 过滤器是否生效，
# (b) 故意触发被拒的 socket(AF_INET)。若过滤器生效，内核按 SECCOMP_RET_KILL_PROCESS
# 以 SIGSYS 终止整个进程（父进程可感知信号退出 → Dart 侧 fail-closed）。
python3 - "$VAULT" <<'PY' || fail "seccomp self-protection check failed"
import os, signal, subprocess, sys
vault = sys.argv[1]
env = dict(os.environ)

def run(args):
    p = subprocess.Popen([vault, "selftest-seccomp"] + args, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, env=env)
    lines = [p.stdout.readline().decode().rstrip("\n") for _ in range(2)]
    p.wait(timeout=10)
    return lines, p.returncode

# (a) 过滤器装载报告 + (b) 网络 socket(AF_INET=2) 被拒 → SIGSYS（永不返回）
lines, rc = run([])
assert lines[0] == "ok seccomp=true", "seccomp filter not active: %r" % lines
assert lines[1] == "", "AF_INET socket must not return a second line: %r" % lines
assert rc == -signal.SIGSYS, "blocked network socket must die by SIGSYS (got %r)" % rc

# (c) 本地 socket(AF_UNIX=1) 放行——D-Bus/libsecret 依赖其工作，绝不能被误杀
lines, rc = run(["1"])
assert lines[0] == "ok seccomp=true", "unexpected seccomp report: %r" % lines
assert lines[1].startswith("ok socket(domain=1)"), "AF_UNIX must be allowed: %r" % lines
assert rc == 0, "AF_UNIX probe must exit cleanly (got %r)" % rc
print("ok")
PY
pass "seccomp self-protection: filter active + AF_INET socket -> SIGSYS; AF_UNIX (D-Bus) allowed, not killed"

# ════════════════════════════════════════════════════════════════════
# 8. Argon2id 自检（RFC 9106 §5.3 向量）
# ════════════════════════════════════════════════════════════════════
OUT=$(run selftest)
case "$OUT" in
  ok*) : ;;
  *) fail "Argon2id selftest failed: $OUT";;
esac
pass "Argon2id selftest (RFC 9106 vector)"

# ════════════════════════════════════════════════════════════════════
# 9. 用户可选 Argon2id 强度：init --kdf-* + set-kdf 重键（不丢数据）
# ════════════════════════════════════════════════════════════════════
KDF1_PW="kdf1-P@ss-强度"

# ① init-m1 --kdf-m 32768 --kdf-t 3 --kdf-p 1 → 头部槽参数反映 32768/3/1，status 同步
OUT=$(printf '%s\n' "$KDF1_PW" | "$VAULT" init-m1 "$DATA_KDF" --kdf-m 32768 --kdf-t 3 --kdf-p 1 2>&1) || true
case "$OUT" in ok\ *) : ;; *) fail "init-m1 --kdf-* failed: $OUT";; esac
run status "$DATA_KDF" | grep -q '"kdf":{"m":32768,"t":3,"p":1}' \
  || fail "init-m1 status should show kdf 32768/3/1"
python3 - "$DATA_KDF" <<'PY' || fail "init-m1 header KDF params mismatch"
import os, struct, sys
b = open(os.path.join(sys.argv[1], "credentials.vault"), "rb").read()
assert b[:4] == b"AVLT" and b[4] == ord("S"), "unexpected magic/version"
assert b[31] == 1, "slot kind must be 1 (passphrase): %r" % b[31]
assert struct.unpack_from("<III", b, 32) == (32768, 3, 1), \
    "slot kdf must be 32768/3/1: %r" % (struct.unpack_from("<III", b, 32),)
print("ok")
PY
pass "init-m1 --kdf-m 32768 --kdf-t 3 --kdf-p 1 (header slot params + status in sync)"

# ② 重键前写入条目（供重键后回读比对）
python3 - "$VAULT" "$DATA_KDF" "$KDF1_PW" <<'PY' || fail "serve set/get before the rekey failed"
import base64, os, subprocess, sys
vault, data, pw = sys.argv[1:4]
def clear_lockout():
    lk = os.path.join(data, "vault.lockout")
    if os.path.exists(lk): os.remove(lk)
def handshake():
    clear_lockout()
    p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=dict(os.environ))
    p.stdin.write(("handshake %s %s %s\n" % (
        base64.b64encode(os.urandom(32)).decode(), base64.b64encode(os.urandom(16)).decode(),
        base64.b64encode(pw.encode()).decode())).encode())
    p.stdin.flush()
    return p, p.stdout.readline().decode().rstrip("\n")
def cmd(p, line, payload=None):
    if payload is None: p.stdin.write((line + "\n").encode())
    else: p.stdin.write((line + "\n" + payload + "\n").encode())
    p.stdin.flush(); return p.stdout.readline().decode().rstrip("\n")
p, resp = handshake()
assert resp.startswith("ok handshake"), "correct passphrase must handshake: %r" % resp
sec = base64.b64encode(b"kdf-entry-value").decode()
assert cmd(p, "set kugou:session", sec) == "ok", "set failed"
assert cmd(p, "get kugou:session") == "ok " + sec, "get read-back mismatch"
assert cmd(p, "quit") == "ok"; p.wait(timeout=10)
print("ok")
PY
pass "serve set/get roundtrip before the rekey (M1)"

# ③ set-kdf --kdf-m 131072 --kdf-t 4 --kdf-p 1 → ok；头部/status 变为 131072/4/1
OUT=$(printf '%s\n' "$KDF1_PW" | "$VAULT" set-kdf "$DATA_KDF" \
        --kdf-m 131072 --kdf-t 4 --kdf-p 1 2>&1) || true
[ "$OUT" = "ok" ] || fail "set-kdf should print ok: $OUT"
run status "$DATA_KDF" | grep -q '"kdf":{"m":131072,"t":4,"p":1}' \
  || fail "status should show kdf 131072/4/1 after set-kdf"
python3 - "$DATA_KDF" <<'PY' || fail "header KDF params mismatch after set-kdf"
import os, struct, sys
b = open(os.path.join(sys.argv[1], "credentials.vault"), "rb").read()
assert b[31] == 1, "slot kind must stay passphrase(1) after rekey: %r" % b[31]
assert struct.unpack_from("<III", b, 32) == (131072, 4, 1), \
    "slot kdf must be 131072/4/1 after rekey: %r" % (struct.unpack_from("<III", b, 32),)
print("ok")
PY
pass "set-kdf --kdf-m 131072 --kdf-t 4 --kdf-p 1 -> ok (header/status updated)"

# ④ 重键后既有条目仍可读（同值）+ trailer 篡改仍被拒
python3 - "$VAULT" "$DATA_KDF" "$KDF1_PW" <<'PY' || fail "entries unreadable after the rekey / tampered trailer not rejected"
import base64, os, subprocess, sys
vault, data, pw = sys.argv[1:4]
path = os.path.join(data, "credentials.vault")
def clear_lockout():
    lk = os.path.join(data, "vault.lockout")
    if os.path.exists(lk): os.remove(lk)
def handshake():
    clear_lockout()
    p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=dict(os.environ))
    p.stdin.write(("handshake %s %s %s\n" % (
        base64.b64encode(os.urandom(32)).decode(), base64.b64encode(os.urandom(16)).decode(),
        base64.b64encode(pw.encode()).decode())).encode())
    p.stdin.flush()
    return p, p.stdout.readline().decode().rstrip("\n")
def cmd(p, line, payload=None):
    if payload is None: p.stdin.write((line + "\n").encode())
    else: p.stdin.write((line + "\n" + payload + "\n").encode())
    p.stdin.flush(); return p.stdout.readline().decode().rstrip("\n")
# 重键后同一口令可解锁，且既有条目（重键前写入）仍回读同值
sec = base64.b64encode(b"kdf-entry-value").decode()
p, resp = handshake()
assert resp.startswith("ok handshake"), "passphrase must still handshake after rekey: %r" % resp
assert cmd(p, "get kugou:session") == "ok " + sec, "entries must survive the rekey intact"
assert cmd(p, "quit") == "ok"; p.wait(timeout=10)
# trailer 篡改 → 解出 K 后 HMAC 失败（verify-before-decrypt）
pristine = open(path, "rb").read()
b = bytearray(pristine); b[-1] ^= 0x01; open(path, "wb").write(bytes(b))
p, resp = handshake()
assert resp.startswith("err"), "tampered trailer must be rejected after rekey: %r" % resp
try: p.stdin.close()
except OSError: pass
p.wait(timeout=10)
open(path, "wb").write(pristine)
print("ok")
PY
pass "set-kdf keeps the data (existing entries read back the same value) + tampered trailer still rejected after the rekey"

# ⑤ set-kdf 错误口令 → SHARE_MISMATCH；vault 文件字节不变
cp "$DATA_KDF/credentials.vault" "$DATA_KDF/before_wrong.vault"
OUT=$(printf '%s\n' "definitely-wrong-pw" | "$VAULT" set-kdf "$DATA_KDF" \
        --kdf-m 65536 --kdf-t 3 --kdf-p 1 2>&1) || true
case "$OUT" in err\ SHARE_MISMATCH*) : ;; *) fail "set-kdf with a wrong passphrase should report SHARE_MISMATCH: $OUT";; esac
cmp -s "$DATA_KDF/credentials.vault" "$DATA_KDF/before_wrong.vault" \
  || fail "a failed set-kdf should not modify the vault file"
pass "set-kdf with a wrong passphrase -> SHARE_MISMATCH, file unchanged (fail-closed, no partial write)"

# ⑥ 越界 --kdf-m 在 init 即被拒（下界/上界）
for BADM in 100 99999999; do
  OUT=$(printf '%s\n' "x" | "$VAULT" init-m1 "$DATA_KDF/bad$BADM" --kdf-m "$BADM" 2>&1) || true
  case "$OUT" in err*) : ;; *) fail "out-of-range --kdf-m $BADM should be rejected: $OUT";; esac
done
pass "out-of-range --kdf-m (100 / 99999999) rejected fast at init"

# ⑦ init-m2a --kdf-m ... + set-kdf：口令+设备槽重键；恢复槽保持不变
KDF2A_PW="kdf2a-P@ss-设备"
M2AKDFOUT=$(printf '%s\n' "$KDF2A_PW" | "$VAULT" init-m2a "$DATA_KDF2A" \
              --kdf-m 32768 --kdf-t 3 --kdf-p 1 2>&1) || true
case "$M2AKDFOUT" in ok\ *) : ;; *) fail "init-m2a --kdf-* failed: $M2AKDFOUT";; esac
KDF2A_CODE=$(printf '%s\n' "$M2AKDFOUT" | awk '{print $3}')
run status "$DATA_KDF2A" | grep -q '"kdf":{"m":32768,"t":3,"p":1}' \
  || fail "status should show kdf 32768/3/1 after the m2a init"
python3 - "$DATA_KDF2A" <<'PY' || fail "m2a init header KDF params mismatch"
import os, struct, sys
b = open(os.path.join(sys.argv[1], "credentials.vault"), "rb").read()
assert b[31] == 4, "slot 1 must be PasswordDevice(4): %r" % b[31]
assert struct.unpack_from("<III", b, 32) == (32768, 3, 1), "password+device slot kdf must be 32768/3/1"
assert b[122] == 3, "slot 2 must be Recovery(3): %r" % b[122]
assert struct.unpack_from("<III", b, 123) == (0, 0, 0), "recovery slot kdf must be placeholder 0"
print("ok")
PY
OUT=$(printf '%s\n' "$KDF2A_PW" | "$VAULT" set-kdf "$DATA_KDF2A" \
        --kdf-m 131072 --kdf-t 4 --kdf-p 1 2>&1) || true
[ "$OUT" = "ok" ] || fail "m2a set-kdf should print ok: $OUT"
run status "$DATA_KDF2A" | grep -q '"kdf":{"m":131072,"t":4,"p":1}' \
  || fail "status should show 131072/4/1 after the m2a set-kdf"
python3 - "$DATA_KDF2A" <<'PY' || fail "m2a header params / recovery slot mismatch after set-kdf"
import os, struct, sys
b = open(os.path.join(sys.argv[1], "credentials.vault"), "rb").read()
assert struct.unpack_from("<III", b, 32) == (131072, 4, 1), "password+device slot kdf must be 131072/4/1"
assert b[122] == 3, "recovery slot kind must stay 3"
assert struct.unpack_from("<III", b, 123) == (0, 0, 0), "recovery slot kdf must stay placeholder 0 (unchanged)"
print("ok")
PY
pass "init-m2a --kdf-* + set-kdf: passphrase+device slot rekeyed to 131072/4/1; recovery slot keeps placeholder 0"

# ⑧ m2a 重键后：口令+设备路径与恢复码路径均可解锁（同一 K，恢复槽未改）
python3 - "$VAULT" "$DATA_KDF2A" "$KDF2A_PW" "$KDF2A_CODE" <<'PY' || fail "unlock/entries failed after the m2a rekey"
import base64, os, subprocess, sys
vault, data, pw, code = sys.argv[1:5]
devkey = os.path.join(data, "device.key")
pristine_dev = open(devkey, "rb").read()
def clear_lockout():
    lk = os.path.join(data, "vault.lockout")
    if os.path.exists(lk): os.remove(lk)
def handshake(secret, label=None, drop_device=False):
    clear_lockout()
    if drop_device and os.path.exists(devkey): os.remove(devkey)
    p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=dict(os.environ))
    fields = [base64.b64encode(os.urandom(32)).decode(), base64.b64encode(os.urandom(16)).decode(),
              base64.b64encode(secret.encode()).decode()]
    if label is not None: fields.append(base64.b64encode(label.encode()).decode())
    try:
        p.stdin.write(("handshake " + " ".join(fields) + "\n").encode()); p.stdin.flush()
    except (BrokenPipeError, OSError):
        pass
    resp = p.stdout.readline().decode().rstrip("\n")
    if drop_device: open(devkey, "wb").write(pristine_dev)
    return p, resp
def cmd(p, line, payload=None):
    if payload is None: p.stdin.write((line + "\n").encode())
    else: p.stdin.write((line + "\n" + payload + "\n").encode())
    p.stdin.flush(); return p.stdout.readline().decode().rstrip("\n")
def close(p):
    try: p.stdin.close()
    except OSError: pass
    p.wait(timeout=10)
# 口令+设备：写入
sec = base64.b64encode(b"m2a-kdf-secret").decode()
p, resp = handshake(pw)
assert resp.startswith("ok handshake"), "m2a password+device must handshake after rekey: %r" % resp
assert cmd(p, "set netease:cookie", sec) == "ok", "m2a set failed after rekey"
assert cmd(p, "quit") == "ok"; close(p)
# 恢复码（缺 device.key）：读到同一值（证明 K 未变、恢复槽未改）
p, resp = handshake(code, label="rec", drop_device=True)
assert resp.startswith("ok handshake"), "m2a recovery code must handshake after rekey: %r" % resp
assert cmd(p, "get netease:cookie") == "ok " + sec, "recovery path must read the value written by the password path"
assert cmd(p, "quit") == "ok"; close(p)
print("ok")
PY
pass "after the m2a rekey: passphrase+device set, recovery code (device.key missing) reads the same value -- recovery slot untouched"

# ⑨ m2a 缺 device.key 时 set-kdf → NEED_RECOVERY（设备因子缺失，非爆破）
mv "$DATA_KDF2A/device.key" "$DATA_KDF2A/device.key.bak"
OUT=$(printf '%s\n' "$KDF2A_PW" | "$VAULT" set-kdf "$DATA_KDF2A" \
        --kdf-m 65536 --kdf-t 3 --kdf-p 1 2>&1) || true
case "$OUT" in err\ NEED_RECOVERY*) : ;; *) fail "m2a with a missing device.key should report NEED_RECOVERY: $OUT";; esac
mv "$DATA_KDF2A/device.key.bak" "$DATA_KDF2A/device.key"
pass "set-kdf with a missing device.key on m2a -> NEED_RECOVERY (guides the user into the recovery flow)"

# ⑩ crypto（含 file 后端）无常口令 KDF → set-kdf 不支持
run init-crypto "$DATA_KDFCR" >/dev/null || fail "crypto init failed"
OUT=$(printf '%s\n' "pw" | "$VAULT" set-kdf "$DATA_KDFCR" \
        --kdf-m 65536 --kdf-t 3 --kdf-p 1 2>&1) || true
case "$OUT" in err*does\ not\ support\ changing\ the\ KDF*) : ;; *) fail "crypto set-kdf should be unsupported: $OUT";; esac
pass "crypto/file set-kdf -> err this mode does not support changing the KDF (no passphrase KDF to rekey)"

# ════════════════════════════════════════════════════════════════════
# 12. 内存护栏（mlock + zeroize）与安全落盘（符号链接 / FIFO 拒绝）
# ════════════════════════════════════════════════════════════════════
# 覆盖 docs/security-review 的 Rust 移植回归与文件系统面：
#   - R1：主密钥/明文缓冲真的 mlock（`selftest-mem` + 会话期 VmLck>0）；
#   - X1：`<file>.tmp` / `<file>.bak` 被预置为符号链接 → 拒绝写入、不穿透覆盖；
#   - X2：`<file>.tmp` 被预置为 FIFO → 拒绝写入（不得挂死在 open(O_WRONLY)）；
#   - X1c：vault 文件本身被换成符号链接 → 拒绝读取（防重定向）。

# R1-a：内存护栏自检（容器内 RLIMIT_MEMLOCK=0 时降级为「仅 zeroize」，如实跳过断言）
MEM_OUT=$("$VAULT" selftest-mem 2>&1) || fail "selftest-mem failed to run"
case "$MEM_OUT" in ok\ memguard\ *) : ;; *) fail "unexpected selftest-mem output: $MEM_OUT";; esac
MEMLOCK_KB=$(ulimit -l 2>/dev/null || echo 0)
case "$MEM_OUT" in
  *locked=true*) pass "memguard: sensitive buffer is mlock'ed (selftest-mem locked=true)";;
  *) if [ "${MEMLOCK_KB:-0}" = "0" ]; then
       echo "  ! RLIMIT_MEMLOCK=0 (restricted environment): memguard degraded to zeroize only, skipping mlock assertion"
     else
       fail "RLIMIT_MEMLOCK=$MEMLOCK_KB but mlock did not take effect: $MEM_OUT"
     fi;;
esac

# R1-b：serve 会话持锁主密钥期间 VmLck > 0；且不被相邻缓冲的 munlock 误解除
DATA_MEM="$(mktemp -d)"
run init-m1 "$DATA_MEM" >/dev/null <<<"mem-pw" || fail "memguard case: init-m1 failed"
python3 - "$VAULT" "$DATA_MEM" <<'PY' || fail "master key not kept mlock'ed during the session"
import base64, os, subprocess, sys
vault, data = sys.argv[1:3]
env = dict(os.environ, ARCHOERA_VAULT_BACKEND="file")
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.PIPE, env=env)
def cmd(line, payload=None):
    p.stdin.write((line + "\n" + (payload + "\n" if payload is not None else "")).encode())
    p.stdin.flush()
    return p.stdout.readline().decode().rstrip("\n")

b32 = base64.b64encode(os.urandom(32)).decode()
b16 = base64.b64encode(os.urandom(16)).decode()
assert cmd("handshake %s %s %s" % (b32, b16, base64.b64encode(b"mem-pw").decode())
           ).startswith("ok handshake")

def vmlck():
    for l in open("/proc/%d/status" % p.pid):
        if l.startswith("VmLck:"):
            return int(l.split()[1])
    return -1

assert vmlck() > 0, "VmLck must be positive while idle (master key pages locked): %d" % vmlck()
assert cmd("set mem:v", base64.b64encode(b"x" * 256).decode()) == "ok"
assert cmd("get mem:v").startswith("ok ")
assert vmlck() > 0, "master key pages unlocked after a command round trip: %d" % vmlck()
close = cmd("quit")
assert close == "ok"
p.stdin.close()
assert p.wait(timeout=15) == 0
print("ok")
PY
rm -rf "$DATA_MEM"
pass "memguard: master key pages stay mlock'ed during the session (VmLck>0, command roundtrips do not unlock them)"

# X1/X2：tmp 与 bak 被预置为符号链接 / FIFO → 拒绝写入且不穿透
DATA_FS="$(mktemp -d)"
CANARY="$(mktemp -d)/canary.txt"
printf 'ORIGINAL-CONTENT' > "$CANARY"
check_no_clobber() { # <场景名>
  [ "$(cat "$CANARY")" = "ORIGINAL-CONTENT" ] || fail "$1: canary overwritten (symlink write-through)"
  [ ! -L "$DATA_FS/credentials.vault" ] || fail "$1: vault file replaced by a symlink (redirected)"
}

run init-m1 "$DATA_FS" >/dev/null <<<"fs-pw" || fail "safe-write case: init-m1 failed"

# 触发一次保存（set），把 vault 应答打到 stdout。独立脚本文件 + timeout，
# 保证 FIFO 场景下旧实现（阻塞在 open(O_WRONLY)）会被 timeout 抓成失败而不是挂死。
# 因临时文件名是**进程唯一**的 `<vault>.tmp.<pid>`（并发安全，见 safefile.rs），
# 攻击面植入必须在 vault 启动后按**它自己的 pid** 落到该名上（本脚本内完成）。
WRITER="$(mktemp)"
cat > "$WRITER" <<'PYEOF'
import base64, os, subprocess, sys
vault, data = sys.argv[1:3]
plant = sys.argv[3] if len(sys.argv) > 3 else ""   # "" | symlink:<target> | fifo:
env = dict(os.environ, ARCHOERA_VAULT_BACKEND="file")
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.PIPE, env=env)
def cmd(line, payload=None):
    p.stdin.write((line + "\n" + (payload + "\n" if payload is not None else "")).encode())
    p.stdin.flush()
    return p.stdout.readline().decode().rstrip("\n")
b32 = base64.b64encode(os.urandom(32)).decode()
b16 = base64.b64encode(os.urandom(16)).decode()
assert cmd("handshake %s %s %s" % (b32, b16, base64.b64encode(b"fs-pw").decode())
           ).startswith("ok handshake")
tmp = os.path.join(data, "credentials.vault.tmp.%d" % p.pid)
if plant:
    kind, _, target = plant.partition(":")
    if kind == "symlink":
        if os.path.lexists(tmp):
            os.remove(tmp)
        os.symlink(target, tmp)
    elif kind == "fifo":
        os.mkfifo(tmp)
r = cmd("set fs:x", base64.b64encode(b"value").decode())
try:
    p.stdin.close()
except OSError:
    pass
p.wait(timeout=15)
print(r)
PYEOF
SERVE_WRITE() { timeout 30 python3 "$WRITER" "$VAULT" "$DATA_FS" "$@" 2>/dev/null; }

# X1-a：实际使用的 tmp 名被植入符号链接 → 拒绝写入（不穿透覆盖、不重定向）
OUT=$(SERVE_WRITE "symlink:$CANARY") || true
case "$OUT" in err*not\ a\ regular\ file*) : ;; *) fail "a symlinked tmp should be rejected on write: $OUT";; esac
check_no_clobber "X1-a(tmp symlink)"
pass "symlink: tmp (<vault>.tmp.<pid>) planted as a symlink -> write rejected (no write-through, no redirect)"

# X2：实际使用的 tmp 名被植入 FIFO（旧实现会永久阻塞在 open(O_WRONLY)）
OUT=$(SERVE_WRITE "fifo:") || fail "FIFO case hung or exited abnormally (the save path must not block)"
case "$OUT" in err*not\ a\ regular\ file*) : ;; *) fail "a FIFO tmp should be rejected on write: $OUT";; esac
pass "FIFO: tmp (<vault>.tmp.<pid>) planted as a FIFO -> write rejected (the save path does not hang)"

# X1-b：bak 预置符号链接（备份为 best-effort，但绝不可穿透覆盖）
rm -f "$DATA_FS/credentials.vault.bak"
ln -s "$CANARY" "$DATA_FS/credentials.vault.bak"
OUT=$(SERVE_WRITE) || true
case "$OUT" in ok) : ;; *) fail "a symlinked bak should not affect the save itself: $OUT";; esac
check_no_clobber "X1-b(bak symlink)"
rm -f "$DATA_FS/credentials.vault.bak"
pass "symlink: bak pre-planted as a symlink -> no write-through (canary untouched)"

# X1-c：vault 文件本身被换成符号链接 → 拒绝读取
DATA_REDIR="$(mktemp -d)"
run init-m1 "$DATA_REDIR" >/dev/null <<<"redir-pw" || fail "redirect case: init-m1 failed"
mv "$DATA_REDIR/credentials.vault" "$DATA_REDIR/real.vault"
ln -s "$DATA_REDIR/real.vault" "$DATA_REDIR/credentials.vault"
OUT=$(run status "$DATA_REDIR" 2>&1) || true
case "$OUT" in err*is\ a\ symlink*) : ;; *) fail "a symlinked vault file should be rejected on read: $OUT";; esac
rm -rf "$DATA_REDIR" "$DATA_FS" "$(dirname "$CANARY")"
rm -f "$WRITER"
pass "symlink: vault file replaced by a symlink -> read rejected (no redirect)"

# ════════════════════════════════════════════════════════════════════
# 13. 沙箱完整性（覆盖所有命令 + denylist 逐条生效）与「非自毁」语义
# ════════════════════════════════════════════════════════════════════
# 13.1 一次性命令同样硬化：`init-*` / `set-kdf` / `destroy` / `status` 也在内存里持有
#      口令与主密钥（`init-m2a` 还会打印恢复码）——必须与 serve 一样武装
#      （Seccomp 过滤器已装载 / `/proc/<pid>/mem` 不可读（dumpable=0）/ core 上限 0）。
# 13.2 denylist **逐条**生效：不只看过滤器是否装载，而是每条被拒系统调用都实际调用一次，
#      内核以 SIGSYS 终止才算生效（名单漂移 / 内核 ABI 差异会在此暴露）。
# 13.3 打爆沙箱**不自毁**：SIGKILL/SIGSEGV 活动会话、篡改/截断 vault、篡改 device.key
#      → 数据未被销毁、仍可解锁；且崩溃不产 core（RLIMIT_CORE=0 + dumpable=0）。
# 13.4 唯一的数据销毁入口是**显式** `destroy`。
DATA_SANDBOX="$(mktemp -d)"
run init-m1 "$DATA_SANDBOX" >/dev/null <<<"sandbox-pw" || fail "sandbox case: init-m1 failed"

python3 - "$PWD/$VAULT" "$DATA_SANDBOX" <<'PY' || fail "sandbox integrity check failed"
import base64, hashlib, os, signal, subprocess, sys, tempfile, time

vault, data = (os.path.abspath(a) for a in sys.argv[1:3])
env = dict(os.environ, ARCHOERA_VAULT_BACKEND="file")
B32 = base64.b64encode(os.urandom(32)).decode()
B16 = base64.b64encode(os.urandom(16)).decode()
PW = base64.b64encode(b"sandbox-pw").decode()
VAL = base64.b64encode(b"must-never-be-destroyed").decode()


def proc_status(pid, key):
    for l in open("/proc/%d/status" % pid):
        if l.startswith(key + ":"):
            return l.split(":", 1)[1].strip()
    return None


def limits(pid, key):
    # 形如 `Max core file size        0                    0                    bytes`
    # → tokens: Max core file size <soft> <hard> bytes
    for l in open("/proc/%d/limits" % pid):
        if l.startswith(key):
            return l.split()[4]
    return None


# ── 13.1 一次性命令硬化采样 ──
# 让 set-kdf 阻塞在「读口令」上（不发送 stdin），从而稳定采样其进程属性；
# 硬化发生在 main() 入口、任何口令/密钥进入内存之前。
p = subprocess.Popen([vault, "set-kdf", data], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.PIPE)
time.sleep(0.3)
assert p.poll() is None, "set-kdf already exited, nothing to sample (expected to block on the passphrase read from stdin)"
assert proc_status(p.pid, "Seccomp") == "2", "one-shot command did not load seccomp: %r" % proc_status(p.pid, "Seccomp")
assert limits(p.pid, "Max core file size") == "0", "one-shot command core limit is not 0"
try:
    fd = os.open("/proc/%d/mem" % p.pid, os.O_RDONLY)
    os.close(fd)
    raise AssertionError("one-shot command /proc/<pid>/mem is still readable (dumpable not cleared)")
except PermissionError:
    pass
p.kill()
p.wait(timeout=30)
print("  ✓ 13.1 one-shot command (set-kdf) hardened: seccomp=2 / mem unreadable / core=0")

# ── 13.2 denylist 逐条生效 ──
out = subprocess.run([vault, "selftest-seccomp", "list"], stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL, env=env, timeout=120)
lines = [l for l in out.stdout.decode().splitlines() if l.startswith("ok denylist")]
assert lines, "selftest-seccomp list produced no output"
txt = lines[0]
killed, total = txt.split("killed=")[1].split(" ")[0].split("/")
assert killed == total and "failed=-" in txt, "denylist has entries that are not enforced: %s" % txt
print("  ✓ 13.2 denylist enforced entry by entry (%s syscalls killed by SIGSYS)" % killed)

# ── 13.3 打爆沙箱不自毁 ──
def unset_lockout():
    lk = os.path.join(data, "vault.lockout")
    if os.path.exists(lk):
        os.remove(lk)


def read_value():
    unset_lockout()
    q = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, env=env)
    q.stdin.write(("handshake %s %s %s\n" % (B32, B16, PW)).encode()); q.stdin.flush()
    hs = q.stdout.readline().decode().rstrip("\n")
    if not hs.startswith("ok handshake"):
        q.kill(); return False, hs
    q.stdin.write(b"get keep:v\n"); q.stdin.flush()
    got = q.stdout.readline().decode().rstrip("\n")
    q.stdin.write(b"quit\n"); q.stdin.flush(); q.stdout.readline()
    q.stdin.close(); q.wait(timeout=30)
    return got == "ok " + VAL, got


# 写入一条要守护的凭据
s = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.PIPE, env=env)
s.stdin.write(("handshake %s %s %s\n" % (B32, B16, PW)).encode()); s.stdin.flush()
hs0 = s.stdout.readline().decode().rstrip("\n")
assert hs0.startswith("ok handshake"), "write session handshake failed: %r (stderr=%r)" % (
    hs0, s.stderr.read(400) if s.poll() is not None else b"")
s.stdin.write(b"set keep:v\n" + VAL.encode() + b"\n"); s.stdin.flush()
r0 = s.stdout.readline().decode().rstrip("\n")
assert r0 == "ok", "write keep:v failed: %r" % r0
s.stdin.write(b"quit\n"); s.stdin.flush(); s.stdout.readline()
s.stdin.close(); s.wait(timeout=30)

vault_file = os.path.join(data, "credentials.vault")
original = open(vault_file, "rb").read()

# (a) 活动会话中被 SIGKILL / SIGSEGV 打爆 → 数据仍在、仍可读、且不产 core
cwd = tempfile.mkdtemp(prefix="sandbox-core-")
for sig in (signal.SIGKILL, signal.SIGSEGV):
    t = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, env=env, cwd=cwd)
    t.stdin.write(("handshake %s %s %s\n" % (B32, B16, PW)).encode()); t.stdin.flush()
    assert t.stdout.readline().decode().startswith("ok handshake")
    t.send_signal(sig)
    t.wait(timeout=30)
    ok, got = read_value()
    assert ok, "credential unreadable after signal %s (possibly destroyed): %r" % (sig, got)
    assert os.path.exists(vault_file), "vault file disappeared"
cores = [f for f in os.listdir(cwd) if f.startswith("core")]
assert not cores, "crash left a core file (RLIMIT_CORE=0 not enforced): %s" % cores
print("  ✓ 13.3a SIGKILL/SIGSEGV kills the session: credentials intact, still readable, no core")

# (b) 篡改 / 截断 vault → serve 被拒，文件不被删除；复原后仍可读
for name, bad in (("flip the trailing byte", original[:-1] + bytes([original[-1] ^ 1])),
                  ("truncate to half", original[: len(original) // 2])):
    open(vault_file, "wb").write(bad)
    q = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, env=env)
    q.stdin.write(("handshake %s %s %s\n" % (B32, B16, PW)).encode()); q.stdin.flush()
    hs = q.stdout.readline().decode().rstrip("\n")
    q.kill(); q.wait(timeout=30)
    assert hs.startswith("err"), "must be rejected after %s: %r" % (name, hs)
    assert os.path.exists(vault_file), "vault file deleted after %s" % name
    open(vault_file, "wb").write(original)
    ok, got = read_value()
    assert ok, "unreadable after restore: %r" % got
print("  ✓ 13.3b tampered/truncated vault: rejected but not deleted, credentials intact after restore")

# (c) 篡改 device.key（m2b）→ 被拒且文件未被删除（未自毁）
d2 = tempfile.mkdtemp(prefix="sandbox-m2b-")
subprocess.run([vault, "init-m2b", d2], stdout=subprocess.DEVNULL, env=env)
dk = os.path.join(d2, "device.key")
orig_dk = open(dk, "rb").read()
open(dk, "wb").write(b"\x00" * 32)
q = subprocess.Popen([vault, "serve", d2], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.PIPE, env=env)
q.stdin.write(("handshake %s %s\n" % (B32, B16)).encode()); q.stdin.flush()
hs = q.stdout.readline().decode().rstrip("\n")
q.kill(); q.wait(timeout=30)
assert hs.startswith("err") and os.path.exists(dk), "tampered device.key: %r" % hs
open(dk, "wb").write(orig_dk)
# 上面的失败握手会写入退避状态（1s 锁定）：清掉以免误判「复原后不可解锁」
lk2 = os.path.join(d2, "vault.lockout")
if os.path.exists(lk2):
    os.remove(lk2)
q = subprocess.Popen([vault, "serve", d2], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.PIPE, env=env)
q.stdin.write(("handshake %s %s\n" % (B32, B16)).encode()); q.stdin.flush()
ok2 = q.stdout.readline().decode().startswith("ok handshake")
q.stdin.write(b"quit\n"); q.stdin.flush(); q.stdout.readline()
q.stdin.close(); q.wait(timeout=30)
assert ok2, "still cannot unlock after restoring device.key"
print("  ✓ 13.3c tampered device.key: rejected but not deleted, unlock still works after restore")

# ── 13.4 唯一销毁入口 = 显式 destroy ──
subprocess.run([vault, "destroy", data], stdout=subprocess.DEVNULL, env=env)
left = sorted(os.listdir(data))
# 唯一允许残留的是跨进程写锁文件（`vault.lock`，内容为空、非敏感面；删除它会让互斥失效）。
assert left == ["vault.lock"], "explicit destroy must leave only vault.lock: %s" % left
print("  ✓ 13.4 the only data destruction entry is an explicit destroy (never destroyed when the sandbox dies)")
PY
rm -rf "$DATA_SANDBOX"
# 13.5 状态文件（`vault.lockout`）被植入 **FIFO / 符号链接 / 超大文件** → 不得挂死或 OOM。
# 退避状态是 best-effort：读取走安全原语（拒绝非普通文件 + 长度上限），异常一律视为「无锁定」，
# 否则植入一个 FIFO 就能让 `read_to_string` 阻塞在 open、把 vault 卡死在握手路径（无超时覆盖）。
python3 - "$PWD/$VAULT" <<'PY' || fail "lockout state file injection guard failed"
import base64, os, select, subprocess, sys, tempfile

vault = os.path.abspath(sys.argv[1])
env = dict(os.environ, ARCHOERA_VAULT_BACKEND="file")
B32 = base64.b64encode(bytes(range(32))).decode()
B16 = base64.b64encode(bytes(range(16))).decode()
PW = base64.b64encode(b"lockout-pw").decode()

for kind in ("fifo", "symlink", "huge"):
    d = tempfile.mkdtemp(prefix="lockout-" + kind + "-")
    subprocess.run([vault, "init-m1", d], input=b"lockout-pw\n", stdout=subprocess.DEVNULL, env=env)
    lk = os.path.join(d, "vault.lockout")
    if kind == "fifo":
        os.mkfifo(lk)
    elif kind == "symlink":
        os.symlink("/dev/zero", lk)      # 无限内容：若不设上限会 OOM / 永不结束
    else:
        open(lk, "wb").write(b"9" * 200000)
    p = subprocess.Popen([vault, "serve", d], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, env=env)
    p.stdin.write(("handshake %s %s %s\n" % (B32, B16, PW)).encode()); p.stdin.flush()
    r, _, _ = select.select([p.stdout], [], [], 10)
    assert r, "vault.lockout=%s: handshake got no reply in 10s (hang)" % kind
    line = p.stdout.readline().decode().rstrip("\n")
    assert line.startswith("ok handshake"), "vault.lockout=%s: must be treated as unlocked and unlock normally, got %r" % (kind, line)
    p.stdin.write(b"quit\n"); p.stdin.flush(); p.stdout.readline()
    p.stdin.close(); p.wait(timeout=30)
print("  ✓ 13.5 vault.lockout replaced with a FIFO / symlink(/dev/zero) / huge file → unlock still ok (no hang, no OOM)")
PY

pass "sandbox integrity + no self-destruct: every command hardened / denylist enforced entry by entry / killing the sandbox never destroys data"

# ════════════════════════════════════════════════════════════════════
# 14. 黄金夹具（golden fixtures）：容器格式与 KDF/HKDF/AEAD 语义的字节兼容锚点
# ════════════════════════════════════════════════════════════════════
# C# 版（app/core/vault/）已删除 → 字节兼容不再靠「活体 oracle 互解互读」，而靠
# **冻结夹具**（app/core/vault-rs/testdata/，由当时的实现一次性生成入库）：
# 每个夹具都必须能解开并读回固定值，且头部结构与记录一致——任何破坏读取兼容性的
# 改动都会在这里失败。重新生成仅在同名格式未变时进行（./gen_testdata.sh）。
python3 - "$PWD/$VAULT" "$PWD/testdata" <<'PY' || fail "golden fixture check failed"
import base64, json, os, shutil, struct, subprocess, sys, tempfile

vault, base = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
env = dict(os.environ)  # 不设 ARCHOERA_VAULT_BACKEND：夹具自带 backend 指纹，须自行配对
B32 = base64.b64encode(bytes(range(32))).decode()
B16 = base64.b64encode(bytes(range(16))).decode()


def load(name):
    """读取夹具（只读基准）→ 复制到临时目录后使用（会话会写 .bak/.lockout）。"""
    src = os.path.join(base, name)
    meta = json.load(open(os.path.join(src, "unlock.json")))
    d = tempfile.mkdtemp(prefix="golden-" + name + "-")
    shutil.copytree(src, d, dirs_exist_ok=True)
    return d, meta


def read_entries(d, fields, expect, label):
    p = subprocess.Popen([vault, "serve", d], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, env=env)
    p.stdin.write(("handshake " + " ".join(fields) + "\n").encode()); p.stdin.flush()
    hs = p.stdout.readline().decode().rstrip("\n")
    assert hs.startswith("ok handshake"), "%s handshake failed: %r" % (label, hs)
    got = {}
    for uid in expect:
        p.stdin.write(("get %s\n" % uid).encode()); p.stdin.flush()
        r = p.stdout.readline().decode().rstrip("\n")
        got[uid] = None if r == "ok null" else base64.b64decode(r.split(" ", 1)[1]).decode()
    p.stdin.write(b"quit\n"); p.stdin.flush(); p.stdout.readline()
    p.stdin.close()
    assert p.wait(timeout=30) == 0, "%s exit code is not 0" % label
    return got


def b64(s):
    return base64.b64encode(s.encode()).decode()


def check_mode(name, d, meta, expect):
    """头部结构（模式/槽位/KDF）与条目值双向核对。"""
    raw = open(os.path.join(d, "credentials.vault"), "rb").read()
    assert raw[:4] == b"AVLT", "%s: magic mismatch" % name
    mode = meta["mode"]
    assert raw[4] == (ord("C") if mode == "crypto" else ord("S")), "%s: mode byte mismatch" % name
    if mode == "crypto":
        blen = raw[40]
        assert raw[41:41 + blen].decode() == meta["backend"], "%s: backend fingerprint mismatch" % name
        got = read_entries(d, [B32, B16], expect, name)
    else:
        assert raw[29] == 1, "%s: alg must be 1 (AES-256-GCM)" % name
        n = raw[30]
        kinds, off = [], 31
        for _ in range(n):
            kinds.append(raw[off])
            m, t, p = struct.unpack_from("<III", raw, off + 1)
            wrapped_len = struct.unpack_from("<H", raw, off + 1 + 12 + 16 + 12)[0]
            off += 1 + 12 + 16 + 12 + 2 + wrapped_len
        assert kinds == meta["slot_kinds"], "%s: slot kinds mismatch %r != %r" % (name, kinds, meta["slot_kinds"])
        if meta.get("kdf"):
            m, t, p = struct.unpack_from("<III", raw, 32)
            assert [m, t, p] == [meta["kdf"]["m"], meta["kdf"]["t"], meta["kdf"]["p"]], \
                "%s: kdf params mismatch %r" % (name, (m, t, p))
        if mode == "m1":
            got = read_entries(d, [B32, B16, b64(meta["password"])], expect, name)
        elif mode == "m2a":
            got = read_entries(d, [B32, B16, b64(meta["password"])], expect, name + " (passphrase)")
            assert got == expect, "%s passphrase path read-back mismatch" % name
            got = read_entries(d, [B32, B16, b64(meta["recovery_code"]), b64("rec")],
                               expect, name + " (recovery code)")
        else:  # m2b：仅设备槽
            got = read_entries(d, [B32, B16], expect, name)
    assert got == expect, "%s read-back mismatch: %r" % (name, got)
    print("  ✓ 14 %s (%s): %s + both entries match" % (
        name, meta["mode"], {"crypto": "'C' header/backend frozen",
                             "m1": "passphrase slot + KDF frozen",
                             "m2a": "pwdev/recovery both HKDF paths",
                             "m2b": "device HKDF"}[meta["mode"]]))


for name in ("crypto-file", "m1", "m2a", "m2b"):
    d, meta = load(name)
    check_mode(name, d, meta, meta["entries"])
    shutil.rmtree(d, ignore_errors=True)
print("ok")
PY
pass "golden fixtures: byte-compat anchors for the 4 mode container formats and KDF/HKDF/AEAD semantics (fixed values read back)"

# ════════════════════════════════════════════════════════════════════
# 15. 写入侧容量上限：单条 / 整库超限必须**落盘前拒绝**（不得写成「下次加载即被拒」的自锁）
# ════════════════════════════════════════════════════════════════════
# 回归实测过的可用性自毁：只在加载侧校验时，一次 4096 KiB 明文 `set` 会「回 ok」，
# 但库此后无法加载（只能靠 .bak 救）；累计 >16 MiB 同理。现两处都在写入侧前置校验。
DATA_CAP="$(mktemp -d)"
run init-m1 "$DATA_CAP" >/dev/null <<<"cap-pw" || fail "capacity case: init-m1 failed"
python3 - "$PWD/$VAULT" "$DATA_CAP" <<'PY' || fail "write-side capacity limit check failed"
import base64, os, subprocess, sys

vault, data = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
env = dict(os.environ, ARCHOERA_VAULT_BACKEND="file")
B32 = base64.b64encode(bytes(range(32))).decode()
B16 = base64.b64encode(bytes(range(16))).decode()
PW = base64.b64encode(b"cap-pw").decode()
MAX_ENTRY = 4 * 1024 * 1024
TAG = 16


def session():
    p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, env=env)
    p.stdin.write(("handshake %s %s %s\n" % (B32, B16, PW)).encode()); p.stdin.flush()
    assert p.stdout.readline().decode().startswith("ok handshake"), "unlock failed (vault self-locked?)"
    return p


def cmd(p, line, payload=None):
    p.stdin.write((line + "\n" + (payload + "\n" if payload is not None else "")).encode())
    p.stdin.flush()
    return p.stdout.readline().decode().rstrip("\n")


def close(p):
    try:
        p.stdin.write(b"quit\n"); p.stdin.flush(); p.stdout.readline()
    except Exception:
        pass
    p.stdin.close(); p.wait(timeout=60)


p = session()
# 边界：明文上限 = 4 MiB − 16B（GCM tag）→ 恰达上限应成功
r_ok = cmd(p, "set keep:limit", base64.b64encode(b"a" * (MAX_ENTRY - TAG)).decode())
assert r_ok == "ok", "plaintext right at the limit must be written ok: %r" % r_ok
# 覆盖成小值腾出空间
assert cmd(p, "set keep:limit", base64.b64encode(b"b").decode()) == "ok"
# 越界 +1B → 必须拒绝
r_bad = cmd(p, "set over:limit", base64.b64encode(b"a" * (MAX_ENTRY - TAG + 1)).decode())
assert r_bad.startswith("err") and "too large" in r_bad, "entry over the limit must be rejected: %r" % r_bad
# 超限尝试后库仍可加载（未自锁）
assert cmd(p, "get over:limit") == "ok null", "rejected entry must not be stored"
# 累计超整库上限 → 拒绝（且此前已写入的条目仍在）
val = base64.b64encode(os.urandom(1536 * 1024)).decode()
last = ""
for i in range(1, 14):
    last = cmd(p, "set fill:%d" % i, val)
    if not last.startswith("ok"):
        break
assert "capacity limit" in last, "store over the limit must be rejected with a capacity limit: %r" % last
close(p)

p = session()          # 关键回归：整库超限后仍能解锁（此前为「文件过大…拒绝加载」）
assert cmd(p, "get fill:1").startswith("ok "), "existing entries must stay intact"
close(p)
print("  ✓ 15 write-side capacity: single-entry boundary (%d B accepted / +1B rejected) and the whole-vault cap are both rejected before writing, no self-lock"
      % (MAX_ENTRY - TAG))
PY
rm -rf "$DATA_CAP"
pass "write-side capacity limits: per-entry/whole-vault overflow rejected before writing (no more \"written then unloadable\" self-lock)"

# ════════════════════════════════════════════════════════════════════
# 16. 并发语义：**兼容并发**（跨进程写锁）而非「最后写者获胜」
# ════════════════════════════════════════════════════════════════════
# 16a 锁原语：外部进程持 `vault.lock` 独占锁时，vault 的写命令必须**阻塞等待**（内核事件唤醒，
#     非轮询），释放后立即完成；崩溃自动释放（无需人工清理）。
# 16b 丢失更新：`set-kdf`（重键）与另一会话的 `set` 交错时，后者必须基于**重键后**的状态保存，
#     否则会把旧 KDF 头部写回（重键被静默回滚）。无锁实现下该用例会失败。
DATA_CONC="$(mktemp -d)"
run init-m1 "$DATA_CONC" >/dev/null <<<"conc-pw" || fail "concurrency case: init-m1 failed"
python3 - "$PWD/$VAULT" "$DATA_CONC" <<'PY' || fail "concurrency semantics check failed"
import base64, fcntl, os, select, subprocess, sys, threading, time

vault, data = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
env = dict(os.environ, ARCHOERA_VAULT_BACKEND="file")
B32 = base64.b64encode(bytes(range(32))).decode()
B16 = base64.b64encode(bytes(range(16))).decode()
PW = base64.b64encode(b"conc-pw").decode()
LOCK = os.path.join(data, "vault.lock")


def session():
    p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, env=env)
    p.stdin.write(("handshake %s %s %s\n" % (B32, B16, PW)).encode()); p.stdin.flush()
    assert p.stdout.readline().decode().startswith("ok handshake"), "unlock failed"
    return p


def cmd(p, line, payload=None):
    p.stdin.write((line + "\n" + (payload + "\n" if payload is not None else "")).encode())
    p.stdin.flush()
    return p.stdout.readline().decode().rstrip("\n")


def close(p):
    try:
        p.stdin.write(b"quit\n"); p.stdin.flush(); p.stdout.readline()
    except Exception:
        pass
    p.stdin.close(); p.wait(timeout=60)


# ── 16a 锁原语：外部持锁 → 写命令阻塞；释放 → 完成 ──
# 注意：握手路径里的「取/建锚点」也会取一次锁（读-改-写），故外部持锁必须**在握手之后**再拿，
# 否则会先卡在握手（那是锁生效的另一种表现，但会让本用例测不到 set 的阻塞）。
assert os.path.exists(LOCK), "lock file must exist after the first write: %s" % LOCK
p = session()
holder = open(LOCK, "r+b")
fcntl.flock(holder.fileno(), fcntl.LOCK_EX)      # 模拟另一进程持锁
result = {}
resumed = threading.Event()

def do_set():
    result["r"] = cmd(p, "set lock:probe", base64.b64encode(b"v").decode())
    resumed.set()

t = threading.Thread(target=do_set); t.start()
blocked = not resumed.wait(timeout=0.8)          # 0.8s 内不应完成
fcntl.flock(holder.fileno(), fcntl.LOCK_UN)
holder.close()
t.join(timeout=30)
assert blocked, "write finished while another process held the lock (lock not working)"
assert result.get("r") == "ok", "write must complete after the lock is released: %r" % result.get("r")
close(p)
print("  ✓ 16a cross-process write lock: writes block while an external process holds the lock, and finish right after release (no polling)")

# ── 16b 丢失更新：CLI 重键（慢，持锁数百 ms～秒）与并发 serve 写入交错，二者都必须保留 ──
# `set-kdf` 是 CLI 命令（不在 serve 协议内），但要持同一把写锁；若无锁，serve 侧会基于
# 「重键前」的状态保存 → 把旧 KDF 头部写回（重键被静默回滚）。有锁则 serve 侧等待后基于新状态保存。
new_kdf = {"m": 131072, "t": 4, "p": 1}
p_set = session()
r1, r2 = {}, {}

def rekey():
    r1["p"] = subprocess.run(
        [vault, "set-kdf", data, "--kdf-m", str(new_kdf["m"]),
         "--kdf-t", str(new_kdf["t"]), "--kdf-p", str(new_kdf["p"])],
        input=b"conc-pw\n", stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, timeout=300)
    r1["out"] = r1["p"].stdout.decode(errors="replace").strip()

def setter():
    time.sleep(0.15)          # 让重键先拿到锁
    r2["r"] = cmd(p_set, "set conc:after", base64.b64encode(b"kept").decode())

t1 = threading.Thread(target=rekey); t2 = threading.Thread(target=setter)
t1.start(); t2.start(); t1.join(); t2.join()
assert r1["p"].returncode == 0 and r1["out"].startswith("ok"), "rekey must be ok: rc=%d %r" % (
    r1["p"].returncode, r1["out"])
assert r2["r"] == "ok", "concurrent set must be ok: %r" % r2["r"]
close(p_set)

# 校验：新 KDF 参数**与**新条目同时存在（否则说明发生了丢失更新）
import struct
raw = open(os.path.join(data, "credentials.vault"), "rb").read()
m, t, pp = struct.unpack_from("<III", raw, 32)
assert (m, t, pp) == (new_kdf["m"], new_kdf["t"], new_kdf["p"]), \
    "rekey lost-update rollback: header kdf=%r" % ((m, t, pp),)
p = session()
got = cmd(p, "get conc:after")
assert got.startswith("ok ") and base64.b64decode(got.split(" ", 1)[1]) == b"kept", \
    "entry written concurrently was lost: %r" % got
close(p)
print("  ✓ 16b no lost update: rekey header (%d/%d/%d) and concurrently written entries both preserved" % (m, t, pp))
PY
rm -rf "$DATA_CONC"
pass "concurrency semantics: compatible concurrency (blocking cross-process write lock) -- no lost updates, released automatically on crash, no polling"

# ════════════════════════════════════════════════════════════════════
# 17. plain（'P'）：显式明文模式 —— init / status / 3 字段 serve / 磁盘明文 / destroy
# ════════════════════════════════════════════════════════════════════
OUT=$(run init-plain "$DATA_PLAIN")
case "$OUT" in
  ok\ *) [ -n "${OUT#ok }" ] || fail "init-plain should return a non-empty anchor";;
  *) fail "init-plain failed: $OUT";;
esac
[ -f "$DATA_PLAIN/credentials.vault" ] || fail "init-plain should create credentials.vault"
[ ! -e "$DATA_PLAIN/secret.key" ] || fail "plain mode should not create secret.key"
[ ! -e "$DATA_PLAIN/device.key" ] || fail "plain mode should not create device.key"
python3 - "$DATA_PLAIN/credentials.vault" <<'PY' || fail "plain header check failed"
import sys
d = open(sys.argv[1], 'rb').read()
assert d[:4] == b'AVLT', "magic mismatch"
assert d[4] == ord('P'), "expected 'P' (plain), got %d" % d[4]
print("ok")
PY
run status "$DATA_PLAIN" | grep -q '"mode":"plain"' || fail "plain status should be mode=plain"
[ "$(stat -c %a "$DATA_PLAIN/credentials.vault")" = "600" ] || fail "plain vault permissions should be 0600"
pass "init-plain: 'P' header + status mode=plain + 0600 + no secret.key/device.key"

PLAIN_SECRET="plain-secret-明文-$(date +%s)"
PLAIN_UID="kugou:session"
python3 - "$VAULT" "$DATA_PLAIN" "$PLAIN_UID" "$PLAIN_SECRET" <<'PY' || fail "plain serve flow failed"
import base64, hashlib, hmac, os, subprocess, sys
vault, data, uid, secret = sys.argv[1:5]
p = subprocess.Popen([vault, "serve", data], stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def cmd(line, payload=None):
    data = line + "\n" + (payload + "\n" if payload else "")
    p.stdin.write(data.encode()); p.stdin.flush()
    return p.stdout.readline().decode().rstrip("\n")
h, c = os.urandom(32), os.urandom(16)
resp = cmd("handshake %s %s" % (base64.b64encode(h).decode(), base64.b64encode(c).decode()))
assert resp.startswith("ok handshake"), "unexpected handshake response: %r" % resp
assert base64.b64decode(resp.split(" ")[3]) == hmac.new(h, c, hashlib.sha256).digest()
payload = base64.b64encode(secret.encode()).decode()
assert cmd("set %s" % uid, payload) == "ok", "set failed"
got = cmd("get %s" % uid)
assert got.startswith("ok ") and base64.b64decode(got.split(" ", 1)[1]).decode() == secret, "get mismatch: %r" % got
assert cmd("quit") == "ok"
p.wait(timeout=5)
print("ok")
PY
grep -aq "$PLAIN_SECRET" "$DATA_PLAIN/credentials.vault" || fail "plain vault should contain plaintext (explicit downgrade semantics)"
pass "plain serve full flow (3-field handshake + set/get/quit) + plaintext directly readable on disk"

run destroy "$DATA_PLAIN" >/dev/null || true
[ ! -e "$DATA_PLAIN/credentials.vault" ] || fail "plain vault should be deleted after destroy"
pass "plain destroy: vault file deleted"

echo "all passed ✔"