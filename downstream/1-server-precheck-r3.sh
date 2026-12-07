#!/usr/bin/env bash
# 官网网页发布 · 第 1 步预检（只读；不改线上，不写 APP_DIR；版本与基线由发布记录决定）。
# 用法：1-server-precheck.sh pre --record FILE     S1：构建之前。只要求发布记录中的基线版本（BASE_VERSION）与线上状态，不要求 BUILD-ACCEPTED。
#       1-server-precheck.sh post --record FILE    S3：构建之后、切换之前。额外核对 BUILD-ACCEPTED 与构建树。
# 在目标主机以 peter 运行。全部通过才输出 PRECHECK-*-OK；任一不符即非零退出。不改预期值，不换用其他清单。
# 状态：准备件（V1-DS 参数化草稿），未执行。
set -euo pipefail
umask 022
export LC_ALL=C TZ=UTC
export PATH="$HOME/toolchains/node-v22.23.3-linux-x64/bin:$PATH"

MODE="${1:-}"
case "$MODE" in
  pre|post) ;;
  *) echo "usage: 1-server-precheck.sh pre|post --record <file>" >&2; exit 2 ;;
esac
[ "$#" -eq 3 ] && [ "${2:-}" = --record ] && [ -n "${3:-}" ] || { echo "usage: 1-server-precheck.sh pre|post --record <file>" >&2; exit 2; }
RECORD="$3"

# ---- CB BEGIN 发布记录共用块（五份草稿必须逐字相同；由 selftest 校验）----
REC_KEYS="VERSION COMMIT TREE PARENT BASE_VERSION BASE_COMMIT10 BASE_MAIN BASE_RAW_SHA BASE_FILTERED_SHA BASE_INDEX_SHA BASE_PUBLISH_COUNT RAW_SHA FILTERED_SHA PUBLISH_COUNT LOCK_ROOT_SHA LOCK_SDK_SHA MANIFEST_DISK_SHA OTA_VER OTA_JSON_SHA OTA_ZIP_NAME OTA_ZIP_SHA NEW_MAIN NEW_MAIN_SHA NEW_INDEX_SHA NEGCTL_ANCESTOR_COMMIT NEGCTL_EXPECTED_HITS"
usage_fail() { echo "USAGE-ERROR: $*" >&2; exit 2; }
load_record() { # 参数：记录文件。每行 KEY=VALUE；键须在白名单内且恰好出现一次；值须符合该键格式；不 source
  local f="$1" k v tab REC_TSV
  [ -n "$f" ] && [ -f "$f" ] && [ ! -L "$f" ] || usage_fail "record missing or a symlink: ${f:-<empty>}"
  if ! REC_TSV="$(awk -v keys="$REC_KEYS" '
    BEGIN { n = split(keys, K, " "); for (i = 1; i <= n; i++) allowed[K[i]] = 1 }
    /^[A-Z][A-Z0-9_]*=[^ \t]+$/ {
      k = $0; sub(/=.*$/, "", k); v = $0; sub(/^[^=]*=/, "", v)
      if (!(k in allowed)) { print "unknown key: " k > "/dev/stderr"; bad = 1; next }
      if (k in seen) { print "duplicate key: " k > "/dev/stderr"; bad = 1; next }
      seen[k] = 1; print k "\t" v; next
    }
    { print "malformed record line " NR > "/dev/stderr"; bad = 1 }
    END {
      for (i = 1; i <= n; i++) if (!(K[i] in seen)) { print "missing key: " K[i] > "/dev/stderr"; bad = 1 }
      exit bad + 0
    }' "$f")"; then usage_fail "record invalid: $f"; fi
  tab="$(printf '\t')"
  while IFS="$tab" read -r k v; do
    case "$k" in
      VERSION) VERSION="$v" ;;
      COMMIT) COMMIT="$v" ;;
      TREE) TREE="$v" ;;
      PARENT) PARENT="$v" ;;
      BASE_VERSION) BASE_VERSION="$v" ;;
      BASE_COMMIT10) BASE_COMMIT10="$v" ;;
      BASE_MAIN) BASE_MAIN="$v" ;;
      BASE_RAW_SHA) BASE_RAW_SHA="$v" ;;
      BASE_FILTERED_SHA) BASE_FILTERED_SHA="$v" ;;
      BASE_INDEX_SHA) BASE_INDEX_SHA="$v" ;;
      BASE_PUBLISH_COUNT) BASE_PUBLISH_COUNT="$v" ;;
      RAW_SHA) RAW_SHA="$v" ;;
      FILTERED_SHA) FILTERED_SHA="$v" ;;
      PUBLISH_COUNT) PUBLISH_COUNT="$v" ;;
      LOCK_ROOT_SHA) LOCK_ROOT_SHA="$v" ;;
      LOCK_SDK_SHA) LOCK_SDK_SHA="$v" ;;
      MANIFEST_DISK_SHA) MANIFEST_DISK_SHA="$v" ;;
      OTA_VER) OTA_VER="$v" ;;
      OTA_JSON_SHA) OTA_JSON_SHA="$v" ;;
      OTA_ZIP_NAME) OTA_ZIP_NAME="$v" ;;
      OTA_ZIP_SHA) OTA_ZIP_SHA="$v" ;;
      NEW_MAIN) NEW_MAIN="$v" ;;
      NEW_MAIN_SHA) NEW_MAIN_SHA="$v" ;;
      NEW_INDEX_SHA) NEW_INDEX_SHA="$v" ;;
      NEGCTL_ANCESTOR_COMMIT) NEGCTL_ANCESTOR_COMMIT="$v" ;;
      NEGCTL_EXPECTED_HITS) NEGCTL_EXPECTED_HITS="$v" ;;
      *) usage_fail "internal: unmapped key $k" ;;
    esac
  done <<EOF
$REC_TSV
EOF
  chk() { printf '%s' "$2" | grep -Eq "$3" || usage_fail "record value has wrong format: $1"; }
  chk VERSION "$VERSION" '^[0-9]+\.[0-9]+\.[0-9]+$'
  chk BASE_VERSION "$BASE_VERSION" '^[0-9]+\.[0-9]+\.[0-9]+$'
  chk OTA_VER "$OTA_VER" '^[0-9]+\.[0-9]+\.[0-9]+$'
  chk COMMIT "$COMMIT" '^[0-9a-f]{40}$'
  chk TREE "$TREE" '^[0-9a-f]{40}$'
  chk PARENT "$PARENT" '^[0-9a-f]{40}$'
  chk BASE_COMMIT10 "$BASE_COMMIT10" '^[0-9a-f]{10}$'
  chk BASE_MAIN "$BASE_MAIN" '^main\.[0-9a-f]{8}\.js$'
  chk NEW_MAIN "$NEW_MAIN" '^main\.[0-9a-f]{8}\.js$'
  chk OTA_ZIP_NAME "$OTA_ZIP_NAME" '^SilentPassUI-[0-9]+\.[0-9]+\.[0-9]+\.zip$'
  chk PUBLISH_COUNT "$PUBLISH_COUNT" '^[1-9][0-9]*$'
  chk BASE_PUBLISH_COUNT "$BASE_PUBLISH_COUNT" '^[1-9][0-9]*$'
  chk BASE_RAW_SHA "$BASE_RAW_SHA" '^[0-9a-f]{64}$'
  chk BASE_FILTERED_SHA "$BASE_FILTERED_SHA" '^[0-9a-f]{64}$'
  chk BASE_INDEX_SHA "$BASE_INDEX_SHA" '^[0-9a-f]{64}$'
  chk RAW_SHA "$RAW_SHA" '^[0-9a-f]{64}$'
  chk FILTERED_SHA "$FILTERED_SHA" '^[0-9a-f]{64}$'
  chk LOCK_ROOT_SHA "$LOCK_ROOT_SHA" '^[0-9a-f]{64}$'
  chk LOCK_SDK_SHA "$LOCK_SDK_SHA" '^[0-9a-f]{64}$'
  chk MANIFEST_DISK_SHA "$MANIFEST_DISK_SHA" '^[0-9a-f]{64}$'
  chk OTA_JSON_SHA "$OTA_JSON_SHA" '^[0-9a-f]{64}$'
  chk OTA_ZIP_SHA "$OTA_ZIP_SHA" '^[0-9a-f]{64}$'
  chk NEW_MAIN_SHA "$NEW_MAIN_SHA" '^[0-9a-f]{64}$'
  chk NEW_INDEX_SHA "$NEW_INDEX_SHA" '^[0-9a-f]{64}$'
  chk NEGCTL_ANCESTOR_COMMIT "$NEGCTL_ANCESTOR_COMMIT" '^[0-9a-f]{40}$'
  chk NEGCTL_EXPECTED_HITS "$NEGCTL_EXPECTED_HITS" '^[1-9][0-9]*$'
}
# ---- CB END ----
load_record "$RECORD"
# 不随版本变化的固定值：GitHub 仓库地址；APP_DIR 为服务器目录名（/var/www/beamio.app/app），不是域名，不改
REPO_URL=https://github.com/CoNET-project/beamio-UI.git
APP_DIR=/var/www/beamio.app/app
COMMIT10="${COMMIT:0:10}"
REF="refs/heads/release/${VERSION}"
REL_DIR="$HOME/claudeTemp/release-${VERSION}-${COMMIT10}"
BASE_REL_DIR="$HOME/claudeTemp/release-${BASE_VERSION}-${BASE_COMMIT10}"

# 严格清单行：64 位小写十六进制 + 两个空格 + ./ + 安全字符路径
STRICT_RE='^[0-9a-f]{64}  \./[A-Za-z0-9._/-]+$'

fail() { echo "PRECHECK-BLOCKED($MODE): $*" >&2; exit 1; }
sha_of() { sha256sum "$1" | awk '{print $1}'; }
# git 不继承用户全局配置（insteadOf、凭据助手等）与 GIT_* 变量
gitc() { env -i HOME="$HOME" PATH="$PATH" LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }

WORK="$(mktemp -d /tmp/beamio-precheck.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

# ---- 0) 运行环境 ----
[ "$(id -un)" = peter ] || fail "must run as peter"
[ "$(node -v)" = v22.23.3 ] || fail "node $(node -v) is not v22.23.3"
[ "$(npm -v)" = 10.9.9 ] || fail "npm $(npm -v) is not 10.9.9"
avail_kb="$(df -Pk "$HOME" | awk 'NR==2{print $4}')"
[ "$avail_kb" -ge 5242880 ] || fail "free space below 5 GiB"
echo "TOOLCHAIN-OK node=$(node -v) npm=$(npm -v) free_kb=$avail_kb"

# ---- 1) GitHub 发布引用仍指向已审提交 ----
# git 版本断言：GIT_CONFIG_GLOBAL 隔离要求 git >= 2.32，更旧版本会静默忽略它
gv="$(gitc --version | awk '{print $3}')"
awk -v v="$gv" 'BEGIN{ sub(/[^0-9.].*$/,"",v); n=split(v,a,"."); ok=(a[1]>2)||(a[1]==2&&a[2]>=32); exit !ok }' || fail "git $gv is below 2.32 (GIT_CONFIG_GLOBAL isolation requires it)"
echo "GIT-OK git $gv >= 2.32"
remote_line="$(gitc ls-remote "$REPO_URL" "$REF")"
[ "$remote_line" = "$(printf '%s\t%s' "$COMMIT" "$REF")" ] || fail "remote $REF is not $COMMIT (got: $remote_line)"
echo "GITHUB-REF-OK $REF=$COMMIT"

# ---- 2) 线上基线清单（BASE_VERSION；S1 与 S3 都必须存在且哈希相符） ----
BASE_RAW="$BASE_REL_DIR/out/web-files.sha256"
[ -f "$BASE_RAW" ] || fail "${BASE_VERSION} baseline list absent: $BASE_RAW (fail closed; owner must supply or decide)"
[ "$(sha_of "$BASE_RAW")" = "$BASE_RAW_SHA" ] || fail "baseline raw manifest hash mismatch"
if grep -Eqv "$STRICT_RE" "$BASE_RAW"; then fail "baseline raw manifest has non-standard lines"; fi
grep -v '  \./update\.json$' "$BASE_RAW" > "$WORK/base-filtered.sha256"
[ "$(sha_of "$WORK/base-filtered.sha256")" = "$BASE_FILTERED_SHA" ] || fail "baseline filtered hash mismatch"
echo "BASELINE-LIST-OK raw=$BASE_RAW_SHA filtered=$BASE_FILTERED_SHA"

# ---- 3) 线上目录：BASE_PUBLISH_COUNT 个文件逐一等于基线（BASE_VERSION）；OTA 不变 ----
[ -d "$APP_DIR" ] && [ ! -L "$APP_DIR" ] || fail "APP_DIR missing or a symlink: $APP_DIR"
symlinks="$(find "$APP_DIR" -type l)" || fail "cannot list symlinks under APP_DIR"
[ -z "$symlinks" ] || fail "symlinks under APP_DIR: $symlinks"
# 原子替换（mv）要求 APP_DIR 子树在同一文件系统内：比较 -xdev 与全量目录数
[ "$(find "$APP_DIR" -xdev -type d | wc -l | tr -d ' ')" = "$(find "$APP_DIR" -type d | wc -l | tr -d ' ')" ] || fail "APP_DIR contains mount points (atomic mv not guaranteed)"
# 剩余空间：APP_DIR 所在文件系统与 /tmp 各至少 1 GiB
app_free_kb="$(df -Pk "$APP_DIR" | awk 'NR==2{print $4}')"; tmp_free_kb="$(df -Pk /tmp | awk 'NR==2{print $4}')"
[ "$app_free_kb" -ge 1048576 ] || fail "free space on APP_DIR filesystem below 1 GiB"
[ "$tmp_free_kb" -ge 1048576 ] || fail "free space on /tmp below 1 GiB"
echo "FS-OK APP_DIR same filesystem (no mount points); free APP_DIR=${app_free_kb}KiB /tmp=${tmp_free_kb}KiB"
( cd "$APP_DIR" && sha256sum --strict --quiet -c "$WORK/base-filtered.sha256" ) || fail "LIVE differs from the ${BASE_VERSION} baseline"
echo "LIVE-BASELINE-OK ${BASE_PUBLISH_COUNT} files equal the ${BASE_VERSION} baseline"
[ "$(sha_of "$APP_DIR/manifest.json")" = "$MANIFEST_DISK_SHA" ] || fail "disk manifest.json differs from the ${BASE_VERSION} baseline (strict server guard; not relaxed; PM decision required)"
echo "DISK-MANIFEST-OK disk manifest.json = $MANIFEST_DISK_SHA (public manifest.json is dynamic and is not compared here)"
[ "$(sha_of "$APP_DIR/update.json")" = "$OTA_JSON_SHA" ] || fail "live update.json changed"
[ "$(sha_of "$APP_DIR/$OTA_ZIP_NAME")" = "$OTA_ZIP_SHA" ] || fail "live OTA ZIP changed"
echo "OTA-OK update.json=$OTA_JSON_SHA zip=$OTA_ZIP_SHA ver=$OTA_VER"

# ---- 4) 仅 post：第 2 步产出的构建 ----
if [ "$MODE" = post ]; then
  RAW="$REL_DIR/out/web-files.sha256"
  [ -f "$REL_DIR/out/BUILD-ACCEPTED.txt" ] || fail "no BUILD-ACCEPTED under $REL_DIR (run S2 first)"
  grep -qx "commit=$COMMIT" "$REL_DIR/out/BUILD-ACCEPTED.txt" || fail "BUILD-ACCEPTED commit mismatch"
  [ -f "$RAW" ] || fail "raw build manifest missing: $RAW"
  [ "$(sha_of "$RAW")" = "$RAW_SHA" ] || fail "raw build manifest hash mismatch"
  if grep -Eqv "$STRICT_RE" "$RAW"; then fail "raw build manifest has non-standard lines"; fi
  grep -qx "$LOCK_ROOT_SHA  package-lock.json" "$REL_DIR/out/locks.sha256" || fail "root lock hash mismatch"
  grep -qx "$LOCK_SDK_SHA  vendor/conet-chat-sdk/package-lock.json" "$REL_DIR/out/locks.sha256" || fail "SDK lock hash mismatch"
  grep -v '  \./update\.json$' "$RAW" > "$WORK/filtered.sha256"
  [ "$(sha_of "$WORK/filtered.sha256")" = "$FILTERED_SHA" ] || fail "filtered manifest hash mismatch"
  W="$REL_DIR/out/build-web"
  [ -d "$W" ] && [ ! -L "$W" ] || fail "build-web missing"
  ( cd "$W" && sha256sum --strict --quiet -c "$WORK/filtered.sha256" ) || fail "build tree differs from filtered manifest (--strict)"
  ( cd "$W" && find . -type f | sed 's#^\./##' | LC_ALL=C sort ) > "$WORK/build-files.txt"
  awk '{ r=$2; sub(/^\.\//,"",r); print r }' "$RAW" | LC_ALL=C sort > "$WORK/raw-files.txt"
  cmp -s "$WORK/build-files.txt" "$WORK/raw-files.txt" || fail "build tree file set differs from raw manifest"
  [ "$(sha_of "$W/static/js/$NEW_MAIN")" = "$NEW_MAIN_SHA" ] || fail "main bundle mismatch"
  echo "RELEASE-DIR-OK $((PUBLISH_COUNT + 1)) build files = ${PUBLISH_COUNT} web + root update.json (excluded from publish set)"
  echo "BUILD-ACCEPTED present; raw=$RAW_SHA filtered=$FILTERED_SHA"
fi

echo "PRECHECK-$MODE-OK $(date -u +%Y-%m-%dT%H:%M:%SZ) commit=$COMMIT filtered=$FILTERED_SHA"
