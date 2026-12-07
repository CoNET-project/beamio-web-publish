#!/usr/bin/env bash
# 官网网页发布 · 第 3 步（S2b 演练 / S3 切换）。
#
# 用法：
#   3-server-backup-and-switch.sh --record FILE --dry-run [--before-readback DIR]
#       服务器只读演练：完整核对构建与线上（含目标预检与多余文件），打印 added/changed/unchanged 与数量；不写线上、不建备份。
#       --before-readback 在演练中仅记录，不核对（BEFORE-READBACK-NOT-CHECKED）。
#   3-server-backup-and-switch.sh --record FILE --dry-run --manifest-only --release-dir DIR --baseline-raw FILE
#       仅清单层面的只读演练：不访问 APP_DIR（输出标明 LIVE-CHECK-SKIPPED、TARGET-PREFLIGHT-SKIPPED）。
#       --release-dir、--baseline-raw 只允许与 --dry-run --manifest-only 同用；--before-readback 不得与 --manifest-only 同用。
#   3-server-backup-and-switch.sh --record FILE --before-readback DIR beamio-<VERSION>-<COMMIT10>-YYYYMMDD
#       正式切换（只执行一次）。备份 ID 须为新目录名。--before-readback 必填：指向 5 号 before 通过后的
#       readback-before-<UTC> 目录（含 READBACK-RESULT.txt）；校验失败即 SWITCH-BLOCKED，退出 1，写入未开始。
#       该目录须在 60 分钟内（5 号 before 与本次切换之间不得超过 60 分钟）。
#
# r3 要点：
#   - flock（同一锁文件 $HOME/pwa-backups/.switch.lock）在任何线上读取之前取得（仅正式切换；演练不取锁、不写）。
#   - 目标预检（演练与切换共用）：符号链接路径、属主与属组、模式为八进制、目标目录可写（[ -w ]）、已存在的新增目标须与新内容相同。
#   - 多余文件：列出 APP_DIR 中既不在基线（BASE_VERSION）、也不在新计划、也不是 OTA 的文件；若其中含待写文件的 .gz/.br 副本（可能被 gzip_static 优先返回），即中止。
#   - 构建 manifest.json 的实际哈希与发布记录键 MANIFEST_DISK_SHA 比对（不符中止）。
# 通过门：S1 post 已通过；BUILD-ACCEPTED 存在；本脚本自行再核线上基线（BASE_PUBLISH_COUNT 个文件逐一等于基线；磁盘 manifest.json = MANIFEST_DISK_SHA；OTA 不变）。
# 写入顺序：①新增文件 → ②改动的非 index 文件 → ③index.html 最后。不写 update.json，不写任何 ZIP，不使用 --delete，不删除旧哈希资源。
# r4：覆盖参数（--release-dir、--baseline-raw）只允许与 --dry-run --manifest-only 同时使用，且两个都要给出。
# 正式切换（S3）必须在 tmux 或 setsid 中运行：SSH 断线不得在写入中途终止本脚本。
# 状态：准备件（V1-DS 参数化草稿），未经独立复核不得在线上使用。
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
# 磁盘 manifest.json 哈希取记录键 MANIFEST_DISK_SHA：构建与线上都必须等于它（严格守卫，不放宽）。
APP_DIR=/var/www/beamio.app/app
STRICT_RE='^[0-9a-f]{64}  \./[A-Za-z0-9._/-]+$'
MODE_RE='^[0-7]{3,4}$'

fail() { echo "SWITCH-BLOCKED: $*" >&2; exit 1; }
sha_of() { sha256sum "$1" | awk '{print $1}'; }
# 列表中是否存在某路径（列表的最后一个字段为路径）
in_list() { awk -v r="$2" '$NF==r{f=1} END{exit !f}' "$1"; }
count_prefix() { awk -v p="$2" 'index($0,p)==1{n++} END{print n+0}' "$1"; }
# 把 readback-before-YYYYMMDDTHHMMSSZ 的时间戳换算为 epoch 秒（GNU 与 BSD date 均尝试）；失败输出空
utc_stamp_epoch() {
  local s="$1" iso
  iso="${s:0:4}-${s:4:2}-${s:6:2} ${s:9:2}:${s:11:2}:${s:13:2}"
  date -u -d "$iso" +%s 2>/dev/null || date -u -j -f "%Y-%m-%d %H:%M:%S" "$iso" +%s 2>/dev/null || true
}
# ---- check_before_readback（3 号，仅正式切换；5 号 before 读回门，概要 §3 ①–⑦；时间窗口 60 分钟，未来偏差 2 分钟）----
check_before_readback() {
  local bd="${BEFORE_DIR%/}" name rr keys host key tsv rows want_rows bad idx idxn now t age
  rget() { # 读取结果文件中唯一的一个键；缺键或重复即失败
    awk -F= -v k="$1" '$1==k{ sub(/^[^=]*=/,""); print; n++ } END{ exit (n==1 ? 0 : 1) }' "$rr"
  }
  name="$(basename "$bd")"
  # ① 真目录、非符号链接，名称格式正确
  [ ! -L "$bd" ] && [ -d "$bd" ] || fail "before-readback is not a real directory: $BEFORE_DIR"
  printf '%s' "$name" | grep -Eq '^readback-before-[0-9]{8}T[0-9]{6}Z$' || fail "before-readback name must be readback-before-YYYYMMDDTHHMMSSZ: $name"
  # ② READBACK-RESULT.txt：键集合精确、mode/result/base_version/record_sha256 符合
  rr="$bd/READBACK-RESULT.txt"
  [ -f "$rr" ] && [ ! -L "$rr" ] || fail "READBACK-RESULT.txt missing or not a regular file in $name"
  grep -Eqv '^[a-z][a-z0-9_]*=[^[:space:]]+$' "$rr" && fail "READBACK-RESULT.txt has malformed lines in $name"
  keys="$(awk -F= '{print $1}' "$rr" | LC_ALL=C sort | paste -sd' ' -)"
  [ "$keys" = "base_version mode record_sha256 result tsv_sha256_beamio_ca tsv_sha256_www_beamio_ca utc" ] || fail "READBACK-RESULT.txt key set differs from the 5-public-readback output in $name"
  [ "$(rget mode)" = before ] || fail "READBACK-RESULT.txt mode is not before in $name"
  [ "$(rget result)" = OK ] || fail "READBACK-RESULT.txt result is not OK in $name"
  [ "$(rget base_version)" = "$BASE_VERSION" ] || fail "READBACK-RESULT.txt base_version differs from the record BASE_VERSION in $name"
  [ "$(rget record_sha256)" = "$(sha_of "$RECORD")" ] || fail "READBACK-RESULT.txt record_sha256 differs from this --record file in $name"
  # ③④⑤⑥ 两主机 TSV：sha 与结果文件一致、行数 = BASE_PUBLISH_COUNT + 3、结果列全为 OK/FIELDS-OK、index.html 行 sha = BASE_INDEX_SHA
  want_rows=$(( BASE_PUBLISH_COUNT + 3 ))
  for pair in beamio.ca:tsv_sha256_beamio_ca www.beamio.ca:tsv_sha256_www_beamio_ca; do
    host="${pair%%:*}"; key="${pair#*:}"
    tsv="$bd/$host.tsv"
    [ -f "$tsv" ] && [ ! -L "$tsv" ] || fail "$host.tsv missing or not a regular file in $name"
    [ "$(sha_of "$tsv")" = "$(rget "$key")" ] || fail "$host.tsv sha256 differs from READBACK-RESULT $key in $name"
    rows="$(wc -l < "$tsv" | tr -d ' ')"
    [ "$rows" = "$want_rows" ] || fail "$host.tsv has $rows lines, expected $want_rows (BASE_PUBLISH_COUNT + 3) in $name"
    bad="$(awk -F'\t' 'NR>1 && $2!="OK" && $2!="FIELDS-OK"{n++} END{print n+0}' "$tsv")"
    [ "$bad" = 0 ] || fail "$host.tsv has $bad row(s) whose result is not OK or FIELDS-OK in $name"
    idxn="$(awk -F'\t' 'NR>1 && $1=="index.html"{n++} END{print n+0}' "$tsv")"
    [ "$idxn" = 1 ] || fail "$host.tsv does not have exactly one index.html row in $name"
    idx="$(awk -F'\t' 'NR>1 && $1=="index.html"{print $4}' "$tsv")"
    [ "$idx" = "$BASE_INDEX_SHA" ] || fail "$host.tsv index.html sha256 is not BASE_INDEX_SHA in $name"
  done
  # ⑦ 时间戳：距现在不超过 60 分钟，且不在未来超过 2 分钟
  now="$(date -u +%s)"
  t="$(utc_stamp_epoch "${name#readback-before-}")"
  [ -n "$t" ] || fail "cannot read the timestamp of $name"
  age=$(( now - t ))
  [ "$age" -le 3600 ] || fail "before-readback is older than 60 minutes (age ${age}s) in $name; re-run the before readback"
  [ "$age" -ge -120 ] || fail "before-readback timestamp is more than 2 minutes in the future in $name"
  echo "BEFORE-READBACK-CHECK-OK $name (record sha, result OK, TSV sha/rows/results, index sha, age ${age}s)"
}

# ---- 参数 ----
MODE=live; MANIFEST_ONLY=0; OVERRIDE=0; REL_GIVEN=0; BASE_GIVEN=0; BK_ID=""; BASE_RAW_ARG=""; RECORD=""; BEFORE_DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) MODE=dry ;;
    --manifest-only) MANIFEST_ONLY=1 ;;
    --release-dir) OVERRIDE=1; REL_GIVEN=1; REL_DIR="${2:?--release-dir needs a path}"; shift ;;
    --baseline-raw) OVERRIDE=1; BASE_GIVEN=1; BASE_RAW_ARG="${2:?--baseline-raw needs a path}"; shift ;;
    --record) [ "$#" -ge 2 ] || usage_fail "--record needs a path"; RECORD="$2"; shift ;;
    --before-readback) [ "$#" -ge 2 ] || usage_fail "--before-readback needs a directory"; BEFORE_DIR="$2"; shift ;;
    -*) fail "unknown option: $1" ;;
    *) [ -z "$BK_ID" ] || fail "only one backup id"; BK_ID="$1" ;;
  esac
  shift
done
# 覆盖参数只允许与 --dry-run --manifest-only 同时使用，且两个路径必须都给出（r4）
if [ "$OVERRIDE" -eq 1 ]; then
  [ "$MODE" = dry ] && [ "$MANIFEST_ONLY" -eq 1 ] && [ "$REL_GIVEN" -eq 1 ] && [ "$BASE_GIVEN" -eq 1 ] || fail "--release-dir and --baseline-raw are allowed only together with --dry-run --manifest-only (both paths)"
fi
if [ "$MANIFEST_ONLY" -eq 1 ] && [ "$MODE" != dry ]; then fail "--manifest-only is only valid with --dry-run"; fi
if [ "$MANIFEST_ONLY" -eq 1 ] && [ "$OVERRIDE" -eq 0 ]; then fail "--manifest-only requires --release-dir and --baseline-raw"; fi
if [ "$MANIFEST_ONLY" -eq 1 ] && [ -n "$BEFORE_DIR" ]; then fail "--before-readback is not allowed with --manifest-only"; fi
[ -n "$RECORD" ] || usage_fail "--record <file> is required"
load_record "$RECORD"
COMMIT10="${COMMIT:0:10}"
[ "$REL_GIVEN" -eq 1 ] || REL_DIR="$HOME/claudeTemp/release-${VERSION}-${COMMIT10}"
BASE_REL_DIR="$HOME/claudeTemp/release-${BASE_VERSION}-${BASE_COMMIT10}"
OLD_MAIN="$BASE_MAIN"
# r4（D-1）：不用 \. 转义，bash 5.x 双引号内会丢失反斜杠使点号成通配；[.] 只匹配字面点号，不放宽校验。
BK_RE="^beamio-${VERSION//./[.]}-${COMMIT10}-[0-9]{8}$"
if [ "$MODE" = live ]; then
  [[ "$BK_ID" =~ $BK_RE ]] || fail "backup id must look like beamio-${VERSION}-${COMMIT10}-YYYYMMDD"
  [ -n "$BEFORE_DIR" ] || fail "live switch requires --before-readback <dir> (the 5-public-readback before directory that passed)"
else
  [ -z "$BK_ID" ] || fail "no backup id in dry-run"
  [ -z "$BEFORE_DIR" ] || echo "BEFORE-READBACK-NOT-CHECKED (dry-run): --before-readback is checked only by the live switch"
fi

[ "$(id -un)" = peter ] || fail "must run as peter"
[ "$(node -v)" = v22.23.3 ] || fail "node $(node -v) is not v22.23.3"

WORK="$(mktemp -d /tmp/beamio-switch-plan.XXXXXX)"
BK=""
WRITE_STARTED=0
on_exit() {
  rc=$?
  # 只清理本次登记的临时文件（名称以 .beamio-release. 开头）
  if [ -n "$BK" ] && [ -f "$BK/tmp.list" ]; then
    while IFS= read -r p; do
      case "$(basename "$p")" in
        .beamio-release.*) if [ -f "$p" ]; then rm -f -- "$p"; fi ;;
      esac
    done < "$BK/tmp.list"
  fi
  if [ "$rc" -ne 0 ] && [ "$WRITE_STARTED" -eq 1 ]; then
    echo "SWITCH-STOPPED rc=$rc: 线上可能处于部分写入状态。保留首次备份 $BK，不重跑本步骤。" >&2
    echo "回退须另获授权：4-server-targeted-rollback.sh $BK_ID --confirm $BK_ID" >&2
  fi
  rm -rf -- "$WORK"
  exit $rc
}
trap on_exit EXIT

# ---- A) 发布构建门 ----
RAW="$REL_DIR/out/web-files.sha256"
[ -f "$RAW" ] || fail "raw build manifest missing: $RAW"
[ "$(sha_of "$RAW")" = "$RAW_SHA" ] || fail "raw manifest hash mismatch"
if grep -Eqv "$STRICT_RE" "$RAW"; then fail "raw manifest has non-standard lines (spaces or unsafe characters)"; fi
if [ "$MANIFEST_ONLY" -eq 0 ]; then
  [ -f "$REL_DIR/out/BUILD-ACCEPTED.txt" ] || fail "BUILD-ACCEPTED missing (run S2 and S2a first)"
  grep -qx "commit=$COMMIT" "$REL_DIR/out/BUILD-ACCEPTED.txt" || fail "BUILD-ACCEPTED commit mismatch"
fi
grep -v '  \./update\.json$' "$RAW" > "$WORK/filtered.sha256"
[ "$(sha_of "$WORK/filtered.sha256")" = "$FILTERED_SHA" ] || fail "filtered manifest hash mismatch"

# 构建树必须严格等于清单：105 个发布文件逐一相符，且整棵树的文件集合 = 原始清单 106 项（多出的只有根 update.json，已排除）
W="$REL_DIR/out/build-web"
[ -d "$W" ] && [ ! -L "$W" ] || fail "build-web missing or a symlink"
( cd "$W" && sha256sum --strict --quiet -c "$WORK/filtered.sha256" ) || fail "build tree differs from filtered manifest (--strict)"
( cd "$W" && find . -type f | sed 's#^\./##' | LC_ALL=C sort ) > "$WORK/build-files.txt"
awk '{ r=$2; sub(/^\.\//,"",r); print r }' "$RAW" | LC_ALL=C sort > "$WORK/raw-files.txt"
cmp -s "$WORK/build-files.txt" "$WORK/raw-files.txt" || fail "build tree file set differs from raw manifest"
echo "BUILD-TREE-OK ${PUBLISH_COUNT} publish files strict-equal the filtered manifest; file set = raw manifest"
# 构建的 manifest.json 实际哈希与常量比对（不符中止）
BUILD_MANIFEST_SHA="$(sha_of "$W/manifest.json")"
[ "$BUILD_MANIFEST_SHA" = "$MANIFEST_DISK_SHA" ] || fail "build manifest.json is $BUILD_MANIFEST_SHA, expected $MANIFEST_DISK_SHA (${BASE_VERSION} baseline); stop"

# ---- B) 计划：每行严格格式；路径安全；新主 JS 在计划内、旧主 JS 不在计划内 ----
if grep -Eqv "$STRICT_RE" "$WORK/filtered.sha256"; then fail "filtered manifest has non-standard lines (spaces or unsafe names)"; fi
awk '{ r=$2; sub(/^\.\//,"",r); print $1, r }' "$WORK/filtered.sha256" > "$WORK/plan.txt"
[ "$(wc -l < "$WORK/plan.txt" | tr -d ' ')" = "$PUBLISH_COUNT" ] || fail "plan is not $PUBLISH_COUNT entries"
[ -z "$(awk '{print $2}' "$WORK/plan.txt" | LC_ALL=C sort | uniq -d)" ] || fail "duplicate paths in plan"
in_list "$WORK/plan.txt" index.html || fail "index.html missing from plan"
while read -r want rel; do
  case "$rel" in
    /*|*..*|*/.*|.*) fail "unsafe path: $rel" ;;
    update.json|*/update.json) fail "update.json must not be in the publish set: $rel" ;;
    *.zip|*.ZIP|*.Zip|*.map|*.MAP) fail "package or map file in publish set: $rel" ;;
  esac
done < "$WORK/plan.txt"
in_list "$WORK/plan.txt" "static/js/$NEW_MAIN" || fail "new main bundle missing from plan"
if in_list "$WORK/plan.txt" "static/js/$OLD_MAIN"; then fail "old main bundle must not be in plan"; fi
echo "PLAN-OK ${PUBLISH_COUNT} entries; paths strict; new main in plan; old main not in plan"

# ---- C) 基线（BASE_VERSION；哈希由发布记录键 BASE_* 对照） ----
if [ -n "$BASE_RAW_ARG" ]; then BR="$BASE_RAW_ARG"; else BR="$BASE_REL_DIR/out/web-files.sha256"; fi
[ -f "$BR" ] || fail "${BASE_VERSION} baseline list absent: $BR (fail closed)"
[ "$(sha_of "$BR")" = "$BASE_RAW_SHA" ] || fail "baseline raw manifest hash mismatch"
if grep -Eqv "$STRICT_RE" "$BR"; then fail "baseline raw manifest has non-standard lines"; fi
grep -v '  \./update\.json$' "$BR" > "$WORK/base-filtered.sha256"
[ "$(sha_of "$WORK/base-filtered.sha256")" = "$BASE_FILTERED_SHA" ] || fail "baseline filtered mismatch"
awk '{ r=$2; sub(/^\.\//,"",r); print $1, r }' "$WORK/base-filtered.sha256" > "$WORK/base-plan.txt"

# ---- D) 正式切换：先取锁（任何线上读取之前）----
if [ "$MODE" = live ]; then
  if [ -e "$HOME/pwa-backups" ] || [ -L "$HOME/pwa-backups" ]; then
    [ -d "$HOME/pwa-backups" ] && [ ! -L "$HOME/pwa-backups" ] || fail "\$HOME/pwa-backups must be a real directory"
  else
    mkdir -p "$HOME/pwa-backups"
  fi
  exec 9>"$HOME/pwa-backups/.switch.lock"
  flock -n 9 || fail "another switch or rollback is running (lock: $HOME/pwa-backups/.switch.lock)"
  echo "LOCK-OK flock -n held before any live read (switch/rollback exclusive)"
fi

# ---- E) 线上守卫（仅非 manifest-only）----
if [ "$MANIFEST_ONLY" -eq 0 ]; then
  [ -d "$APP_DIR" ] && [ ! -L "$APP_DIR" ] || fail "APP_DIR missing or a symlink"
  symlinks="$(find "$APP_DIR" -type l)" || fail "cannot list symlinks under APP_DIR"
  [ -z "$symlinks" ] || fail "symlinks under APP_DIR: $symlinks"
  ( cd "$APP_DIR" && sha256sum --strict --quiet -c "$WORK/base-filtered.sha256" ) || fail "LIVE differs from the ${BASE_VERSION} baseline; stop"
  [ "$(sha_of "$APP_DIR/manifest.json")" = "$MANIFEST_DISK_SHA" ] || fail "disk manifest.json differs from the ${BASE_VERSION} baseline (strict server guard; not relaxed; PM decision required)"
  [ "$(sha_of "$APP_DIR/update.json")" = "$OTA_JSON_SHA" ] || fail "live update.json changed"
  [ "$(sha_of "$APP_DIR/$OTA_ZIP_NAME")" = "$OTA_ZIP_SHA" ] || fail "live OTA ZIP changed"
  echo "GUARD-BEFORE-OK ${BASE_PUBLISH_COUNT} live files equal the ${BASE_VERSION} baseline; OTA unchanged; DISK-MANIFEST-OK"
else
  echo "LIVE-CHECK-SKIPPED (manifest-only dry run; APP_DIR not accessed)"
fi

# ---- E2) 5 号 before 读回门（仅正式切换；失败即 SWITCH-BLOCKED，写入尚未开始，线上与备份均未动）----
if [ "$MODE" = live ]; then
  check_before_readback
fi

# ---- F) 分类：计划 对 基线（BASE_VERSION；线上已逐一核等于基线，故分类以清单为准）----
awk 'NR==FNR{ base[$2]=$1; next }
     { rel=$2; if (!(rel in base)) print "added", rel;
               else if (base[rel]==$1) print "unchanged", rel;
               else print "changed", rel }' "$WORK/base-plan.txt" "$WORK/plan.txt" > "$WORK/classify.txt"
awk 'NR==FNR{ plan[$2]=1; next } !($2 in plan) { print "baseline_only", $2 }' "$WORK/plan.txt" "$WORK/base-plan.txt" >> "$WORK/classify.txt"
awk '$1=="added"{print $2}' "$WORK/classify.txt" > "$WORK/added.list"
awk '$1=="changed"{print $2}' "$WORK/classify.txt" > "$WORK/changed.list"
awk '$1=="unchanged"{print $2}' "$WORK/classify.txt" > "$WORK/unchanged.list"
awk '$1=="baseline_only"{print $2}' "$WORK/classify.txt" > "$WORK/baseline-only.list"

echo "== CLASSIFICATION (计划 对 ${BASE_VERSION} 基线)"
echo "added=$(wc -l < "$WORK/added.list" | tr -d ' ')  changed=$(wc -l < "$WORK/changed.list" | tr -d ' ')  unchanged=$(wc -l < "$WORK/unchanged.list" | tr -d ' ')  baseline_only(保留，不删除)=$(wc -l < "$WORK/baseline-only.list" | tr -d ' ')"
echo "-- assets/: added=$(count_prefix "$WORK/added.list" assets/) changed=$(count_prefix "$WORK/changed.list" assets/) unchanged=$(count_prefix "$WORK/unchanged.list" assets/)"
echo "-- vendor/: added=$(count_prefix "$WORK/added.list" vendor/) changed=$(count_prefix "$WORK/changed.list" vendor/) unchanged=$(count_prefix "$WORK/unchanged.list" vendor/)"
echo "-- added:";   sed 's/^/   + /' "$WORK/added.list"
echo "-- changed:"; sed 's/^/   ~ /' "$WORK/changed.list"
echo "-- baseline_only:"; sed 's/^/   - /' "$WORK/baseline-only.list"
in_list "$WORK/added.list" "static/js/$NEW_MAIN" || fail "new main bundle must be classified as added"
if in_list "$WORK/plan.txt" "static/js/$OLD_MAIN"; then fail "old main in plan"; fi
echo "ASSERT-OK new main $NEW_MAIN is added; old main $OLD_MAIN is not in plan"
in_list "$WORK/changed.list" index.html || fail "index.html must be a change (state unexpected)"
# manifest.json：构建与基线（BASE_VERSION）同为 MANIFEST_DISK_SHA，必须 unchanged，且不得进入写入集合
in_list "$WORK/unchanged.list" manifest.json || fail "manifest.json must be unchanged vs the ${BASE_VERSION} baseline (this switch never writes it)"
if in_list "$WORK/changed.list" manifest.json || in_list "$WORK/added.list" manifest.json; then fail "manifest.json must not be in the write set"; fi
echo "MANIFEST-UNCHANGED-OK build manifest.json actual=$BUILD_MANIFEST_SHA = ${BASE_VERSION} baseline; not in the write set"

# ---- G) 目标预检（演练与切换共用；仅非 manifest-only）----
check_no_symlink_path() { # 参数：相对路径；沿路径逐级检查，任一级为符号链接即中止
  local p="$APP_DIR" c
  local IFS=/
  for c in $1; do
    p="$p/$c"
    [ ! -L "$p" ] || fail "symlink in target path: $p"
  done
}
PRIMARY_GROUP="$(id -gn)"
base_sha_of() { awk -v r="$1" '$2==r{print $1}' "$WORK/base-plan.txt"; }
new_sha_of()  { awk -v r="$1" '$2==r{print $1}' "$WORK/plan.txt"; }
if [ "$MANIFEST_ONLY" -eq 0 ]; then
  : > "$WORK/preflight.txt"
  while IFS= read -r rel; do
    f="$APP_DIR/$rel"
    check_no_symlink_path "$rel"
    [ -f "$f" ] && [ ! -L "$f" ] || fail "changed target is not a regular file: $rel"
    read -r own grp mode <<< "$(stat -c '%U %G %a' "$f")"
    printf '%s\n' "$mode" | grep -Eq "$MODE_RE" || fail "mode of $rel is not octal: $mode"
    [ "$own" = peter ] && [ "$grp" = "$PRIMARY_GROUP" ] || fail "owner/group of $rel is $own:$grp (need peter:$PRIMARY_GROUP); stop for review"
    [ "$(sha_of "$f")" = "$(base_sha_of "$rel")" ] || fail "changed target is not the ${BASE_VERSION} baseline: $rel"
    [ -w "$(dirname "$f")" ] && [ -x "$(dirname "$f")" ] || fail "directory not writable by peter: $(dirname "$f")"
    printf 'changed\t%s\t%s:%s\t%s\n' "$rel" "$own" "$grp" "$mode" >> "$WORK/preflight.txt"
  done < "$WORK/changed.list"
  while IFS= read -r rel; do
    f="$APP_DIR/$rel"
    check_no_symlink_path "$rel"
    if [ -e "$f" ] || [ -L "$f" ]; then
      [ -f "$f" ] && [ ! -L "$f" ] || fail "added target exists and is not a regular file: $rel"
      [ "$(sha_of "$f")" = "$(new_sha_of "$rel")" ] || fail "added target already exists with different content: $rel"
      printf 'existing-same\t%s\n' "$rel" >> "$WORK/preflight.txt"
    else
      printf 'added\t%s\n' "$rel" >> "$WORK/preflight.txt"
    fi
    d="$(dirname "$f")"
    while [ ! -e "$d" ]; do d="$(dirname "$d")"; done
    [ -d "$d" ] && [ ! -L "$d" ] && [ -w "$d" ] && [ -x "$d" ] || fail "nearest existing directory is not writable by peter: $d"
  done < "$WORK/added.list"
  echo "TARGET-PREFLIGHT-OK changed=$(grep -c '^changed' "$WORK/preflight.txt" || true) (owner/group/mode checked) added=$(grep -c '^added' "$WORK/preflight.txt" || true) (dirs writable; symlink-free)"
  echo "-- changed targets (owner:group mode):"; awk -F'\t' '$1=="changed"{print "   " $2 "  " $3 "  " $4}' "$WORK/preflight.txt"

  # 多余文件：APP_DIR 中既不在基线（BASE_VERSION）、也不在新计划、也不是 OTA 的文件（人工核对）；待写文件的 .gz/.br 副本则中止
  ( cd "$APP_DIR" && find . -type f | sed 's#^\./##' | LC_ALL=C sort ) > "$WORK/live-files.txt"
  { awk '{p=$2; sub(/^\.\//,"",p); print p}' "$WORK/base-filtered.sha256"; awk '{print $2}' "$WORK/plan.txt"; echo update.json; echo "$OTA_ZIP_NAME"; } | LC_ALL=C sort -u > "$WORK/known.txt"
  LC_ALL=C comm -23 "$WORK/live-files.txt" "$WORK/known.txt" > "$WORK/extra.txt"
  cat "$WORK/changed.list" "$WORK/added.list" | while IFS= read -r rel; do
    for x in gz br; do
      if in_list "$WORK/extra.txt" "$rel.$x"; then echo "$rel.$x"; fi
    done
  done > "$WORK/collisions.txt"
  n_extra="$(wc -l < "$WORK/extra.txt" | tr -d ' ')"
  n_pre="$(grep -Ec '\.(gz|br)$' "$WORK/extra.txt" || true)"
  echo "EXTRA-FILES (not in the ${BASE_VERSION} baseline, not in the new plan, not OTA): $n_extra; of which pre-compressed (*.gz/*.br): $n_pre — informational, for human review"
  sed 's/^/   ? /' "$WORK/extra.txt"
  if [ -s "$WORK/collisions.txt" ]; then
    echo "-- PRE-COMPRESSED COLLISION (would shadow new files if nginx gzip_static is on):"; sed 's/^/   ! /' "$WORK/collisions.txt"
    fail "pre-compressed copies of files to be written exist; PM decision required (not relaxed)"
  fi
  echo "EXTRA-FILES-OK no pre-compressed collision with files to be written"
else
  echo "TARGET-PREFLIGHT-SKIPPED (manifest-only dry run; APP_DIR not accessed)"
  echo "EXTRA-FILES-SKIPPED (manifest-only dry run)"
fi

if [ "$MODE" = dry ]; then
  if [ "$MANIFEST_ONLY" -eq 1 ]; then kind="manifest-only"; else kind="server-readonly"; fi
  echo "DRY-RUN-OK ($kind): no writes performed; target preflight and extra-file review as above"
  exit 0
fi

# ================= 以下为正式切换（会写线上；锁已在 D 取得）=================

# ---- H) 备份 ----
BK="$HOME/pwa-backups/$BK_ID"
[ ! -e "$BK" ] || fail "backup id already exists; refuse reuse: $BK"
mkdir -m 700 "$BK" "$BK/replaced"
: > "$BK/tmp.list"
cp "$WORK/plan.txt" "$BK/plan.txt"
cp "$WORK/base-plan.txt" "$BK/baseline-${BASE_VERSION}.plan.txt"
cp "$WORK/base-filtered.sha256" "$BK/baseline-${BASE_VERSION}.filtered.sha256"
cp "$WORK/classify.txt" "$BK/classify.txt"
cp "$WORK/added.list" "$BK/added.list"
cp "$WORK/changed.list" "$BK/changed.list"
cp "$WORK/unchanged.list" "$BK/unchanged.list"
cp "$WORK/baseline-only.list" "$BK/baseline-only.list"
cp "$WORK/preflight.txt" "$BK/preflight.txt"
cp "$WORK/extra.txt" "$BK/extra-files.txt"
( cd "$APP_DIR" && find . -maxdepth 1 -name '*.zip' -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum ) > "$BK/zips.before.sha256"

: > "$BK/stat-before.tsv"
: > "$BK/stat-expected.tsv"
: > "$BK/replaced.sha256"
# 改动的既有文件：先备份，再记录属主、属组、权限（写入后必须保持）
while IFS= read -r rel; do
  f="$APP_DIR/$rel"
  check_no_symlink_path "$rel"
  [ -f "$f" ] && [ ! -L "$f" ] || fail "changed target is not a regular file: $rel"
  read -r own grp mode <<< "$(stat -c '%U %G %a' "$f")"
  printf '%s\n' "$mode" | grep -Eq "$MODE_RE" || fail "mode of $rel is not octal: $mode"
  [ "$own" = peter ] && [ "$grp" = "$PRIMARY_GROUP" ] || fail "owner/group of $rel is $own:$grp (need peter:$PRIMARY_GROUP); stop for review"
  cur="$(sha_of "$f")"
  [ "$cur" = "$(base_sha_of "$rel")" ] || fail "changed target is not the ${BASE_VERSION} baseline: $rel"
  mkdir -p "$BK/replaced/$(dirname "$rel")"
  cp -p "$f" "$BK/replaced/$rel"
  [ "$(sha_of "$BK/replaced/$rel")" = "$cur" ] || fail "backup copy mismatch: $rel"
  printf '%s  ./%s\n' "$cur" "$rel" >> "$BK/replaced.sha256"
  printf '%s %s %s %s\n' "$rel" "$own" "$grp" "$mode" >> "$BK/stat-before.tsv"
  printf '%s %s %s %s\n' "$rel" "$own" "$grp" "$mode" >> "$BK/stat-expected.tsv"
done < "$BK/changed.list"
# 新增文件：不得已存在（除非内容已等于新值）；期望属主、属组与 644
while IFS= read -r rel; do
  check_no_symlink_path "$rel"
  f="$APP_DIR/$rel"
  if [ -e "$f" ] || [ -L "$f" ]; then
    [ -f "$f" ] && [ ! -L "$f" ] || fail "added target exists and is not a regular file: $rel"
    [ "$(sha_of "$f")" = "$(new_sha_of "$rel")" ] || fail "added target already exists with different content: $rel"
  fi
  printf '%s %s %s 644\n' "$rel" peter "$PRIMARY_GROUP" >> "$BK/stat-expected.tsv"
done < "$BK/added.list"
{
  echo "backup=$BK_ID"
  echo "utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "commit=$COMMIT"
  echo "raw_manifest_sha256=$RAW_SHA filtered_manifest_sha256=$FILTERED_SHA"
  echo "baseline_filtered_sha256=$BASE_FILTERED_SHA"
  echo "added=$(wc -l < "$BK/added.list" | tr -d ' ') changed=$(wc -l < "$BK/changed.list" | tr -d ' ') unchanged=$(wc -l < "$BK/unchanged.list" | tr -d ' ') baseline_only=$(wc -l < "$BK/baseline-only.list" | tr -d ' ')"
} > "$BK/cutover-input.txt"
echo "BACKUP-OK $BK changed=$(wc -l < "$BK/changed.list" | tr -d ' ') added=$(wc -l < "$BK/added.list" | tr -d ' ')"

# ---- I) 写入：①新增 ②改动的非 index ③index.html 最后；每个经同目录临时文件 + 原子 mv ----
install_one() { # 参数：相对路径、权限
  local rel="$1" mode="$2" target dir tmp want
  want="$(new_sha_of "$rel")"
  target="$APP_DIR/$rel"
  check_no_symlink_path "$rel"
  dir="$(dirname "$target")"
  mkdir -p "$dir"
  tmp="$(mktemp "$dir/.beamio-release.XXXXXX")"
  printf '%s\n' "$tmp" >> "$BK/tmp.list"
  cp "$REL_DIR/out/build-web/$rel" "$tmp"
  chmod "$mode" "$tmp"
  [ "$(sha_of "$tmp")" = "$want" ] || fail "temp hash mismatch: $rel"
  mv -f "$tmp" "$target"
}

WRITE_STARTED=1
while IFS= read -r rel; do
  [ "$rel" = index.html ] && continue
  install_one "$rel" 644
done < "$BK/added.list"
while IFS= read -r rel; do
  [ "$rel" = index.html ] && continue
  mode="$(awk -v r="$rel" '$1==r{print $4}' "$BK/stat-before.tsv")"
  install_one "$rel" "$mode"
done < "$BK/changed.list"
mode="$(awk -v r=index.html '$1==r{print $4}' "$BK/stat-before.tsv")"
install_one index.html "$mode"

# ---- J) 写入后守卫 ----
( cd "$APP_DIR" && sha256sum --strict --quiet -c "$WORK/filtered.sha256" ) || fail "post-switch ${PUBLISH_COUNT}-file strict check failed"
[ "$(sha_of "$APP_DIR/update.json")" = "$OTA_JSON_SHA" ] || fail "update.json changed during cutover"
[ "$(sha_of "$APP_DIR/$OTA_ZIP_NAME")" = "$OTA_ZIP_SHA" ] || fail "OTA ZIP changed during cutover"
[ "$(sha_of "$APP_DIR/manifest.json")" = "$MANIFEST_DISK_SHA" ] || fail "manifest.json changed during cutover (it must stay the baseline)"
( cd "$APP_DIR" && find . -maxdepth 1 -name '*.zip' -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum ) > "$BK/zips.after.sha256"
cmp -s "$BK/zips.before.sha256" "$BK/zips.after.sha256" || fail "ZIP set changed"
: > "$BK/stat-after.tsv"
while IFS= read -r rel; do
  read -r own grp mode <<< "$(stat -c '%U %G %a' "$APP_DIR/$rel")"
  printf '%s %s %s %s\n' "$rel" "$own" "$grp" "$mode" >> "$BK/stat-after.tsv"
done < <(cat "$BK/changed.list" "$BK/added.list")
awk 'NR==FNR{ want[$1]=$2" "$3" "$4; next } { if (want[$1] != $2" "$3" "$4) { print "STAT-MISMATCH " $1; bad++ } } END{ exit bad+0 }' \
  "$BK/stat-expected.tsv" "$BK/stat-after.tsv" || fail "owner/group/mode differs from expected after write"
echo "GUARD-AFTER-OK ${PUBLISH_COUNT} files strict-equal the new manifest; update.json and all ZIPs unchanged; owner/group/mode as expected; manifest.json unchanged"
echo "CUTOVER-OK index_sha256=$(sha_of "$APP_DIR/index.html") main=$NEW_MAIN"
echo "ROLLBACK: BK=$BK_ID  (path $BK)"
echo "NEXT: S4 公网读回：5-public-readback.sh after"
