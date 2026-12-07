#!/usr/bin/env bash
# 官网网页发布 · 定向回退（备用）：只在真实故障且另获授权时使用。
# 用法：4-server-targeted-rollback.sh <备份ID> --confirm <备份ID> --record FILE（备份ID 形如 beamio-<VERSION>-<COMMIT10>-YYYYMMDD）
# 只放回第 3 步替换过的既有文件（changed.list，本版预期为 index.html 与 asset-manifest.json），index.html 最后。
# 不做整目录恢复；不删除任何文件（第 3 步新增的主 JS 等保留，旧 index 不引用它们）；不写 update.json，不写任何 ZIP。
# 回退后立即运行 5-public-readback.sh before，应全部回到发布记录中的基线（BASE_VERSION）。
#
# r4 要点：
#   - LOCK_HELD：只有取得 $HOME/pwa-backups/.switch.lock（与 3- 同一把锁）之后，on_exit 才会清理本实例登记的临时文件。
#     取锁失败的实例（例如与另一个正在运行的回退并发）不触碰对方的 tmp.list，也不删除对方的临时文件。
#   - on_exit 同时清理 .beamio-rollback.* 与 .beamio-release.*（后者可能是被中断的切换遗留）。
#   - 写入前核对：路径集合一致、模式为八进制、目标路径无符号链接、目标目录可写、磁盘 manifest.json 为基线；写入后再核一次磁盘 manifest.json。
#
# 重要：钱包数据兼容性（C19–C21）未验证。回退只作最后手段，风险见 ROLLBACK-NOTES.md；执行须另获授权。
# 状态：准备件（V1-DS 参数化草稿），未执行，未经独立复核不得在线上使用。
set -euo pipefail
umask 022
export LC_ALL=C TZ=UTC
export PATH="$HOME/toolchains/node-v22.23.3-linux-x64/bin:$PATH"

# ---- 发布记录（--record，唯一参数来源；不 source）----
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
# ---- 不随版本变化的固定值 ----
# APP_DIR 为服务器目录名（/var/www/beamio.app/app），不是域名，不改。
APP_DIR=/var/www/beamio.app/app
STRICT_RE='^[0-9a-f]{64}  \./[A-Za-z0-9._/-]+$'
MODE_RE='^[0-7]{3,4}$'

fail() { echo "ROLLBACK-BLOCKED: $*" >&2; exit 1; }
sha_of() { sha256sum "$1" | awk '{print $1}'; }
check_no_symlink_path() { # 参数：相对路径；沿路径逐级检查，任一级为符号链接即中止
  local p="$APP_DIR" c
  local IFS=/
  for c in $1; do
    p="$p/$c"
    [ ! -L "$p" ] || fail "symlink in target path: $p"
  done
}

BK_ID="${1:-}"
[ -n "$BK_ID" ] || usage_fail "usage: 4-server-targeted-rollback.sh <backup-id> --confirm <backup-id> --record <file>"
[ "$#" -eq 5 ] && [ "${4:-}" = --record ] && [ -n "${5:-}" ] || usage_fail "usage: 4-server-targeted-rollback.sh <backup-id> --confirm <backup-id> --record <file>"
RECORD="$5"
load_record "$RECORD"
COMMIT10="${COMMIT:0:10}"
# r4（D-1）：不用 \. 转义，bash 5.x 双引号内会丢失反斜杠使点号成通配；[.] 只匹配字面点号，不放宽校验。
BK_RE="^beamio-${VERSION//./[.]}-${COMMIT10}-[0-9]{8}$"
[[ "$BK_ID" =~ $BK_RE ]] || fail "backup id must look like beamio-${VERSION}-${COMMIT10}-YYYYMMDD"
[ "${2:-}" = --confirm ] && [ "${3:-}" = "$BK_ID" ] || fail "explicit '--confirm $BK_ID' required (fault authorization only)"
[ "$(id -un)" = peter ] || fail "must run as peter"
[ "$(node -v)" = v22.23.3 ] || fail "node $(node -v) is not v22.23.3"

BK="$HOME/pwa-backups/$BK_ID"
WORK="$(mktemp -d /tmp/beamio-rollback.XXXXXX)"
LOCK_HELD=0
WRITE_STARTED=0
on_exit() {
  rc=$?
  # 仅在本实例取得锁之后才清理；取锁失败的实例不碰 tmp.list（它属于正在运行的另一个实例）
  if [ "$LOCK_HELD" -eq 1 ] && [ -f "$BK/tmp.list" ]; then
    while IFS= read -r p; do
      case "$(basename "$p")" in
        .beamio-rollback.*|.beamio-release.*) if [ -f "$p" ]; then rm -f -- "$p"; fi ;;
      esac
    done < "$BK/tmp.list"
  fi
  if [ "$rc" -ne 0 ] && [ "$WRITE_STARTED" -eq 1 ]; then
    echo "ROLLBACK-STOPPED rc=$rc: 线上可能处于部分回退状态。保留备份 $BK，请人工核对后回报。" >&2
  fi
  rm -rf -- "$WORK"
  exit $rc
}
trap on_exit EXIT

# ---- 0) 锁：与 3- 为同一把锁，在读取备份与线上之前取得 ----
[ -d "$HOME/pwa-backups" ] && [ ! -L "$HOME/pwa-backups" ] || fail "\$HOME/pwa-backups must be a real directory"
exec 9>"$HOME/pwa-backups/.switch.lock"
flock -n 9 || fail "another switch or rollback is running (lock: $HOME/pwa-backups/.switch.lock)"
LOCK_HELD=1
echo "LOCK-OK flock -n held before any backup or live read"

# ---- 1) 备份目录与清单完整性（全部在第一次写入之前）----
[ -d "$BK" ] && [ ! -L "$BK" ] || fail "backup directory missing or a symlink: $BK"
for f in changed.list replaced.sha256 plan.txt baseline-${BASE_VERSION}.plan.txt baseline-${BASE_VERSION}.filtered.sha256 zips.before.sha256 stat-before.tsv; do
  [ -f "$BK/$f" ] || fail "backup file missing: $f"
done
[ "$(sha_of "$BK/baseline-${BASE_VERSION}.filtered.sha256")" = "$BASE_FILTERED_SHA" ] || fail "backup baseline list is not the ${BASE_VERSION} baseline (hash mismatch)"
if grep -Eqv "$STRICT_RE" "$BK/replaced.sha256"; then fail "replaced.sha256 has non-standard lines"; fi
if grep -Eq '(^|/)update\.json$|\.[Zz][Ii][Pp]$' "$BK/changed.list"; then fail "changed.list names update.json or a ZIP"; fi
grep -qx index.html "$BK/changed.list" || fail "changed.list lacks index.html"
if grep -qx 'manifest.json' "$BK/changed.list"; then fail "changed.list names manifest.json (the switch never writes it; refuse)"; fi
# changed.list 与 replaced.sha256 的路径集合必须相等（去掉 ./ 后逐行比较）
awk '{p=$2; sub(/^\.\//,"",p); print p}' "$BK/replaced.sha256" | LC_ALL=C sort > "$WORK/replaced-paths.txt"
LC_ALL=C sort "$BK/changed.list" > "$WORK/changed-sorted.txt"
cmp -s "$WORK/replaced-paths.txt" "$WORK/changed-sorted.txt" || fail "changed.list and replaced.sha256 do not list the same paths"
# stat-before.tsv 的路径集合与模式
awk '{print $1}' "$BK/stat-before.tsv" | LC_ALL=C sort > "$WORK/stat-paths.txt"
cmp -s "$WORK/stat-paths.txt" "$WORK/changed-sorted.txt" || fail "stat-before.tsv and changed.list do not list the same paths"
bad_mode="$(awk '{print $4}' "$BK/stat-before.tsv" | grep -Ev "$MODE_RE" || true)"
[ -z "$bad_mode" ] || fail "stat-before.tsv has a non-octal mode: $bad_mode"
( cd "$BK/replaced" && sha256sum --strict --quiet -c "$BK/replaced.sha256" ) || fail "backup file hashes do not match the recorded values"
# 每个备份文件必须等于基线（BASE_VERSION）中的同路径哈希
awk 'NR==FNR{ b[$2]=$1; next } { if (b[$2] != $1) { print "BASELINE-MISMATCH " $2; bad++ } } END{ exit bad+0 }' \
  "$BK/baseline-${BASE_VERSION}.filtered.sha256" "$BK/replaced.sha256" || fail "a backup entry is not the ${BASE_VERSION} baseline"
echo "BACKUP-VERIFIED $(wc -l < "$BK/replaced.sha256" | tr -d ' ') files = ${BASE_VERSION} baseline (strict); path sets and modes consistent"

# ---- 2) 线上现状（写入前）----
[ -d "$APP_DIR" ] && [ ! -L "$APP_DIR" ] || fail "APP_DIR missing or a symlink"
while read -r rel; do
  f="$APP_DIR/$rel"
  check_no_symlink_path "$rel"
  [ -f "$f" ] && [ ! -L "$f" ] || fail "live target missing or not a regular file: $rel"
  cur="$(sha_of "$f")"
  new="$(awk -v r="$rel" '$2==r{print $1}' "$BK/plan.txt")"
  base="$(awk -v r="$rel" '$2==r{print $1}' "$BK/baseline-${BASE_VERSION}.plan.txt")"
  [ "$cur" = "$new" ] || [ "$cur" = "$base" ] || fail "live file is neither the new nor the baseline content: $rel (stop; inspect)"
  d="$(dirname "$f")"
  [ -w "$d" ] && [ -x "$d" ] || fail "directory not writable by peter: $d"
done < "$BK/changed.list"
[ "$(sha_of "$APP_DIR/manifest.json")" = "$MANIFEST_DISK_SHA" ] || fail "disk manifest.json is not the ${BASE_VERSION} baseline before rollback (strict; PM decision required)"
[ "$(sha_of "$APP_DIR/update.json")" = "$OTA_JSON_SHA" ] || fail "live update.json changed before rollback"
[ "$(sha_of "$APP_DIR/$OTA_ZIP_NAME")" = "$OTA_ZIP_SHA" ] || fail "live OTA ZIP changed before rollback"
echo "LIVE-STATE-OK each restore target is new or baseline, symlink-free and in a writable directory; DISK-MANIFEST-OK before"

# ---- 3) 放回：非 index 先；index.html 最后；每个经同目录临时文件 + 原子 mv ----
restore_one() {
  local rel="$1" sha mode target dir tmp
  sha="$(awk -v r="$rel" '{p=$2; sub(/^\.\//,"",p); if (p==r) print $1}' "$BK/replaced.sha256")"
  mode="$(awk -v r="$rel" '$1==r{print $4}' "$BK/stat-before.tsv")"
  target="$APP_DIR/$rel"
  dir="$(dirname "$target")"
  tmp="$(mktemp "$dir/.beamio-rollback.XXXXXX")"
  printf '%s\n' "$tmp" >> "$BK/tmp.list"
  cp "$BK/replaced/$rel" "$tmp"
  chmod "$mode" "$tmp"
  [ "$(sha_of "$tmp")" = "$sha" ] || fail "temp hash mismatch: $rel"
  mv -f "$tmp" "$target"
  [ "$(sha_of "$target")" = "$sha" ] || fail "restored hash mismatch: $rel"
}
touch "$BK/tmp.list"   # 追加登记，不清空（取锁之后才执行）
WRITE_STARTED=1
while IFS= read -r rel; do
  [ "$rel" = index.html ] && continue
  restore_one "$rel"
done < "$BK/changed.list"
restore_one index.html
echo "RESTORE-OK $(wc -l < "$BK/changed.list" | tr -d ' ') files; index.html restored last"

# ---- 4) 守卫：整体 BASE_PUBLISH_COUNT 个文件（--strict）回到基线（BASE_VERSION）；磁盘 manifest.json（写入后再核）、OTA 与 ZIP 未变 ----
( cd "$APP_DIR" && sha256sum --strict --quiet -c "$BK/baseline-${BASE_VERSION}.filtered.sha256" ) || fail "post-rollback: live does not equal the full ${BASE_VERSION} baseline"
[ "$(sha_of "$APP_DIR/manifest.json")" = "$MANIFEST_DISK_SHA" ] || fail "disk manifest.json is not the ${BASE_VERSION} baseline after rollback (strict; PM decision required)"
[ "$(sha_of "$APP_DIR/update.json")" = "$OTA_JSON_SHA" ] || fail "update.json changed"
[ "$(sha_of "$APP_DIR/$OTA_ZIP_NAME")" = "$OTA_ZIP_SHA" ] || fail "OTA ZIP changed"
( cd "$APP_DIR" && find . -maxdepth 1 -name '*.zip' -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum ) > "$BK/zips.rollback-after.sha256"
cmp -s "$BK/zips.before.sha256" "$BK/zips.rollback-after.sha256" || fail "ZIP set changed"
echo "ROLLBACK-OK ${BASE_PUBLISH_COUNT} files equal the ${BASE_VERSION} baseline (strict); DISK-MANIFEST-OK after; update.json and all ZIPs unchanged"
echo "NEXT: 运行 5-public-readback.sh before（应全部为 ${BASE_VERSION} 基线值）。新增文件未删除，属预期。"
