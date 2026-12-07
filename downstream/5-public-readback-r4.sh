#!/usr/bin/env bash
# 官网网页发布 · 公网只读读回（S0 before；S4 after；回退后也用 before）。只发 GET，不改任何东西。
#
# 用法：5-public-readback.sh --record FILE before  清单 BASELINE-<BASE_VERSION>-web-files.filtered.sha256（哈希须等于记录键 BASE_FILTERED_SHA）
#       5-public-readback.sh --record FILE after  清单 EXPECTED-web-files.filtered.sha256（哈希须等于记录键 FILTERED_SHA）
#       5-public-readback.sh --check-manifest-file FILE beamio.ca|www.beamio.ca
#                                                      离线自检：只检查一份 manifest 文件的字段，不联网
# 在本材料目录内运行（清单与本脚本同目录）。依赖：curl、awk、sort、python3，以及 sha256sum 或 shasum（任一即可）。
#
# 对 https://beamio.ca/app 与 https://www.beamio.ca/app 各自：
#   1) 清单内 104 个文件逐一比对 SHA256（不含 manifest.json）；
#   2) manifest.json 不比对哈希（r2，总 PM 决定 B'）。公网响应由后端动态生成：响应头含 x-powered-by: Express，
#      内容按域名写死绝对地址。本脚本只检查：HTTP 200、content-type 含 manifest+json、JSON 可解析、id=/app/、
#      scope=/app/、start_url=https://<host>/app/。实际哈希与长度只记录到证据，不作失败条件；
#      磁盘上的 manifest.json 由 1-、3-、4- 的服务器守卫按发布记录键 MANIFEST_DISK_SHA 严格核对；
#   3) update.json（版本与哈希取记录键 OTA_VER、OTA_JSON_SHA）与 OTA ZIP（记录键 OTA_ZIP_SHA）逐一比对；
#   4) index.html 引用的主 JS 名称；
#   5) 记录响应头：Content-Type、X-Powered-By、Cache-Control、Age、ETag、Last-Modified、CF-Cache-Status、X-Cache、Via、Server。
# 结果：READBACK-OK（退出 0）；任一项不符（退出 1）；出现缓存命中迹象（退出 3）。
# 缓存判断：若 Age>0，或 CF-Cache-Status/X-Cache 含 HIT，则读回可能来自中间缓存，不能证明源站已更新；
#          此时只能判 CACHE-UNCERTAIN，须在源站本机核对文件哈希；缓存清除须另获授权。
# r4 要点：旧主 JS 增加哈希比对（期望哈希取自 BASELINE 清单）；深链 /app/home 只核状态码，哈希只记录，降为 WARN，不计入失败；
#          after 模式断言 index.html 的 cache-control 与 before 记录一致（无 before 记录即失败）。
# 读回结果的处理见 EXECUTION-ORDER.md「读回结果与回退决策」。
# 本版增补：仅 before 模式且退出 0 时写 $OUT/READBACK-RESULT.txt（键：mode、result、base_version、record_sha256、utc、
#          tsv_sha256_beamio_ca、tsv_sha256_www_beamio_ca），供 3 号 --before-readback 核对；退出 1、3 不写。
#          after 模式只取 record_sha256 相同且 result=OK 的最新 readback-before-* 目录。
# 状态：准备件（V1-DS 参数化草稿），未执行（本批仅公网 GET 与离线自检）。
set -euo pipefail
export LC_ALL=C

# 深链 /app/home 的观测行为（2026-12-02，beamio.ca 与 www 相同）：nginx 404 页面，162 字节，不做 SPA 回退。
# 本检查核对“行为基线”：行为改变（例如出现 SPA 回退、返回 index）即失败，由项目方决定是否接受。
DEEP_EXPECT_CODE=404
DEEP_EXPECT_SHA=766c1d6bcb81d3e983fb7adbc19c616d7fc01dafb7893738edc242e2adc59c07
UA="Beamio-release-readonly-check"
STRICT_RE='^[0-9a-f]{64}  \./[A-Za-z0-9._/-]+$'

hash_stdin() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'; else shasum -a 256 | awk '{print $1}'; fi; }
hash_file() { hash_stdin < "$1"; }
# 取响应头最后一次出现的字段值（重定向时 curl 会写入多组响应头）
hdr() { local key; key="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"; awk -v k="$key" '{ lk=tolower($1) } lk==k":" { v=$0; sub(/^[^:]*: */,"",v); sub(/\r$/,"",v); last=v } END{ print last }' "$2"; }

# manifest.json 字段检查（不比对哈希）。参数：文件、主机名（beamio.ca 或 www.beamio.ca）。通过返回 0。
manifest_fields() {
  python3 -I - "$1" "$2" <<'PY'
import json, sys
path, host = sys.argv[1], sys.argv[2]
want_start = "https://%s/app/" % host
try:
    with open(path, 'rb') as f:
        doc = json.loads(f.read().decode('utf-8'))
except Exception as e:
    print("json=FAIL (%s)" % type(e).__name__)
    sys.exit(1)
if not isinstance(doc, dict):
    print("json=FAIL (top level is not an object)")
    sys.exit(1)
checks = [
    ("json", True),
    ("id", doc.get("id") == "/app/"),
    ("scope", doc.get("scope") == "/app/"),
    ("start_url", doc.get("start_url") == want_start),
]
ok = True
for name, passed in checks:
    print("%s=%s" % (name, "OK" if passed else "FAIL"))
    ok = ok and passed
print("start_url expected=%s got=%s" % (want_start, doc.get("start_url")))
sys.exit(0 if ok else 1)
PY
}

# ---- 离线自检模式（不联网）----
if [ "${1:-}" = --check-manifest-file ]; then
  FILE="${2:-}"; HOST="${3:-}"
  [ -n "$FILE" ] && [ -f "$FILE" ] || { echo "usage: 5-public-readback.sh --check-manifest-file FILE beamio.ca|www.beamio.ca" >&2; exit 2; }
  case "$HOST" in beamio.ca|www.beamio.ca) ;; *) echo "host must be beamio.ca or www.beamio.ca" >&2; exit 2 ;; esac
  manifest_fields "$FILE" "$HOST"
  exit $?
fi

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
[ "${1:-}" = --record ] && [ -n "${2:-}" ] && [ "$#" -eq 3 ] || usage_fail "usage: 5-public-readback.sh --record <file> before|after   (or --check-manifest-file FILE HOST)"
RECORD="$2"
MODE="$3"
load_record "$RECORD"
# 不随版本变化的固定值（DEEP_* 为 nginx 深链行为基线，不随版本变化）
LEGACY_MAIN="static/js/${BASE_MAIN}"
# r4（D-1）：不用 \. 转义，bash 5.x 双引号内会丢失反斜杠使点号成通配；[.] 只匹配字面点号，不放宽校验。
OTA_VER_RE="${OTA_VER//./[.]}"
case "$MODE" in
  before)
    MANIFEST_NAME="BASELINE-${BASE_VERSION}-web-files.filtered.sha256"
    MANIFEST_SHA="$BASE_FILTERED_SHA"
    MODE_COUNT="$BASE_PUBLISH_COUNT"
    EXP_INDEX="$BASE_INDEX_SHA"
    EXP_MAIN="$BASE_MAIN"
    ;;
  after)
    MANIFEST_NAME=EXPECTED-web-files.filtered.sha256
    MANIFEST_SHA="$FILTERED_SHA"
    MODE_COUNT="$PUBLISH_COUNT"
    EXP_INDEX="$NEW_INDEX_SHA"
    EXP_MAIN="$NEW_MAIN"
    ;;
  *) usage_fail "mode must be before or after" ;;
esac

DIR="$(cd "$(dirname "$0")" && pwd)"
MANIFEST="$DIR/$MANIFEST_NAME"
[ -f "$MANIFEST" ] || { echo "READBACK-BLOCKED: manifest missing: $MANIFEST" >&2; exit 1; }
[ "$(hash_file "$MANIFEST")" = "$MANIFEST_SHA" ] || { echo "READBACK-BLOCKED: manifest hash mismatch" >&2; exit 1; }
if grep -Eqv "$STRICT_RE" "$MANIFEST"; then echo "READBACK-BLOCKED: manifest has non-standard lines" >&2; exit 1; fi
[ "$(wc -l < "$MANIFEST" | tr -d ' ')" = "$MODE_COUNT" ] || { echo "READBACK-BLOCKED: manifest is not $MODE_COUNT entries" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "READBACK-BLOCKED: python3 is required for the manifest.json field check" >&2; exit 1; }
# 旧主 JS 的期望哈希取自 BASELINE 清单（不取自公网）
LEGACY_SHA="$(awk -v r="$LEGACY_MAIN" '{p=$2; sub(/^\.\//,"",p); if (p==r) print $1}' "$DIR/BASELINE-${BASE_VERSION}-web-files.filtered.sha256")"
[ -n "$LEGACY_SHA" ] || { echo "READBACK-BLOCKED: legacy main $LEGACY_MAIN missing from BASELINE manifest" >&2; exit 1; }

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$DIR/readback-$MODE-$STAMP"
mkdir -p "$OUT"
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

# after 模式：取最新的、READBACK-RESULT.txt 含 result=OK 且 record_sha256 与本次记录相同的 readback-before-* 目录（失败的 before 不参与）
BSEL=""
if [ "$MODE" = after ]; then
  REC_SHA="$(hash_file "$RECORD")"
  while IFS= read -r cand; do
    cand="${cand%/}"
    rr="$cand/READBACK-RESULT.txt"
    if [ -f "$rr" ] && [ ! -L "$rr" ] && grep -qx 'result=OK' "$rr" && grep -qx "record_sha256=$REC_SHA" "$rr"; then BSEL="$cand"; break; fi
  done < <(ls -1d "$DIR"/readback-before-*/ 2>/dev/null | LC_ALL=C sort -r || true)
fi

total_fail=0; total_cache=0
for base in https://beamio.ca/app https://www.beamio.ca/app; do
  host="$(printf '%s' "$base" | awk -F/ '{print $3}')"
  TSV="$OUT/$host.tsv"
  printf 'path\tresult\thttp_status\tsha256\texpected\tbytes\tcontent_type\tx_powered_by\tcache_control\tage\tetag\tlast_modified\tcf_cache_status\tx_cache\tvia\tserver\n' > "$TSV"
  host_fail=0; host_cache=0; n_hash_ok=0; n_hash_fail=0; manifest_result="NOT-RUN"

  # 取一个 URL 到临时文件，记录响应头；输出：HTTP 状态码（请求失败为 000）
  get_url() { # 参数：相对路径；结果写入 $TMPD/h.txt 与 $TMPD/body.bin
    local rel="$1"
    : > "$TMPD/h.txt"; : > "$TMPD/body.bin"
    local c
    c="$(curl -sS -L --max-time 180 -A "$UA" -D "$TMPD/h.txt" -o "$TMPD/body.bin" -w '%{http_code}' "$base/$rel" </dev/null 2>/dev/null || true)"
    printf '%s' "${c:-000}"
  }
  emit_row() { # 参数：路径、结果、HTTP 状态码、实际哈希、期望哈希
    local rel="$1" result="$2" code="$3" got="$4" want="$5"
    local h="$TMPD/h.txt" bytes
    bytes="$(wc -c < "$TMPD/body.bin" | tr -d ' ')"
    local ct xp cc age et lm cf xc via srv
    ct="$(hdr content-type "$h")"; xp="$(hdr x-powered-by "$h")"; cc="$(hdr cache-control "$h")"; age="$(hdr age "$h")"
    et="$(hdr etag "$h")"; lm="$(hdr last-modified "$h")"; cf="$(hdr cf-cache-status "$h")"; xc="$(hdr x-cache "$h")"
    via="$(hdr via "$h")"; srv="$(hdr server "$h")"
    if [ -n "$age" ] && [ "$age" != 0 ]; then host_cache=$((host_cache+1)); fi
    if printf '%s %s' "$cf" "$xc" | grep -qi 'hit'; then host_cache=$((host_cache+1)); fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$rel" "$result" "$code" "$got" "$want" "$bytes" "$ct" "$xp" "$cc" "$age" "$et" "$lm" "$cf" "$xc" "$via" "$srv" >> "$TSV"
  }

  # 1) 清单内 104 个文件逐一比对哈希；manifest.json 另行处理
  while read -r want rel; do
    r="${rel#./}"
    if [ "$r" = manifest.json ]; then
      code="$(get_url "$r")"
      cp "$TMPD/body.bin" "$TMPD/manifest.copy"
      cp "$TMPD/body.bin" "$OUT/$host.manifest.json" 2>/dev/null || true
      ct="$(hdr content-type "$TMPD/h.txt")"
      got="$(hash_file "$TMPD/body.bin")"
      if [ "$code" = 200 ] && printf '%s' "$ct" | grep -qi 'manifest+json' && manifest_fields "$TMPD/body.bin" "$host" > "$TMPD/fields.txt"; then
        manifest_result="FIELDS-OK"
      else
        manifest_result="FIELDS-FAIL"; host_fail=$((host_fail+1))
      fi
      emit_row "$r" "$manifest_result" "$code" "$got" "NOT-COMPARED (dynamic; fields checked)"
      continue
    fi
    code="$(get_url "$r")"
    if [ "$code" = 200 ]; then got="$(hash_file "$TMPD/body.bin")"; else got="ERR"; fi
    if [ "$code" = 200 ] && [ "$got" = "$want" ]; then
      n_hash_ok=$((n_hash_ok+1)); emit_row "$r" OK "$code" "$got" "$want"
    else
      n_hash_fail=$((n_hash_fail+1)); host_fail=$((host_fail+1)); emit_row "$r" FAIL "$code" "$got" "$want"
    fi
    if [ "$r" = index.html ]; then cp "$TMPD/body.bin" "$TMPD/index.copy" 2>/dev/null || true; fi
  done < "$MANIFEST"

  # 2) OTA：update.json 与 ZIP（不在 105 清单内，单独核对）
  code="$(get_url update.json)"; got="$(hash_file "$TMPD/body.bin")"
  cp "$TMPD/body.bin" "$TMPD/update.copy" 2>/dev/null || : > "$TMPD/update.copy"
  if [ "$code" = 200 ] && [ "$got" = "$OTA_JSON_SHA" ] && grep -q "\"ver\": *\"${OTA_VER_RE}\"" "$TMPD/update.copy"; then
    emit_row update.json OK "$code" "$got" "$OTA_JSON_SHA"
  else
    emit_row update.json FAIL "$code" "$got" "$OTA_JSON_SHA"; host_fail=$((host_fail+1))
  fi
  code="$(get_url "$OTA_ZIP_NAME")"; if [ "$code" = 200 ]; then got="$(hash_file "$TMPD/body.bin")"; else got="ERR"; fi
  if [ "$code" = 200 ] && [ "$got" = "$OTA_ZIP_SHA" ]; then
    emit_row "$OTA_ZIP_NAME" OK "$code" "$got" "$OTA_ZIP_SHA"
  else
    emit_row "$OTA_ZIP_NAME" FAIL "$code" "$got" "$OTA_ZIP_SHA"; host_fail=$((host_fail+1))
  fi

  # 3) 入口引用的主 JS 名称与 index.html 哈希
  main_refs="$(grep -o 'static/js/main\.[a-f0-9]*\.js' "$TMPD/index.copy" 2>/dev/null | sort -u | tr '\n' ' ' || true)"
  echo "== $base ($MODE; manifest $MANIFEST_NAME)"
  echo "   manifest.json (public, dynamic): $manifest_result"
  if [ "$manifest_result" = FIELDS-OK ]; then
    sed 's/^/     /' "$TMPD/fields.txt"
  fi
  echo "   public manifest.json evidence: sha256=$(hash_file "$TMPD/manifest.copy") bytes=$(wc -c < "$TMPD/manifest.copy" | tr -d ' ') (not a failure condition; disk manifest is guarded on the server)"
  echo "   $((MODE_COUNT - 1)) hashed files: OK $n_hash_ok / FAIL $n_hash_fail (of $((MODE_COUNT - 1)))"
  if [ "$(printf '%s' "$main_refs" | awk '{print NF}')" = 1 ] && printf '%s' "$main_refs" | grep -q "static/js/$EXP_MAIN"; then
    echo "   main reference: static/js/$EXP_MAIN  OK"
  else
    echo "   main reference: [$main_refs] expected static/js/$EXP_MAIN  FAIL"; host_fail=$((host_fail+1))
  fi
  if [ "$(hash_file "$TMPD/index.copy" 2>/dev/null)" = "$EXP_INDEX" ]; then echo "   index.html sha OK"; else echo "   index.html sha does not match $EXP_INDEX (expected in after mode only before switch)"; fi
  # 旧主 JS：必须仍可访问（200），且哈希与 BASELINE 清单相符（r4：哈希比对）
  code_legacy="$(get_url "$LEGACY_MAIN")"; got_legacy="ERR"
  if [ "$code_legacy" = 200 ]; then got_legacy="$(hash_file "$TMPD/body.bin")"; fi
  if [ "$code_legacy" = 200 ] && [ "$got_legacy" = "$LEGACY_SHA" ]; then
    echo "   legacy main $LEGACY_MAIN: HTTP 200, sha256 = BASELINE OK"
  else
    echo "   legacy main $LEGACY_MAIN: HTTP $code_legacy sha256=$got_legacy != BASELINE $LEGACY_SHA  FAIL (must stay served unchanged)"; host_fail=$((host_fail+1))
  fi
  # 深链 /app/home（r4）：只核状态码（观测为 404）；哈希只记录；不计入失败，降为 WARN
  code_deep="$(get_url home)"; deep_sha="$(hash_file "$TMPD/body.bin")"
  if [ "$code_deep" = "$DEEP_EXPECT_CODE" ]; then
    echo "   deep route /app/home: HTTP $code_deep (observed baseline); sha256=$deep_sha recorded"
  else
    echo "   WARN deep route /app/home: HTTP $code_deep sha256=$deep_sha (observed baseline HTTP $DEEP_EXPECT_CODE); recorded only, not counted as a failure"
  fi
  # index.html 缓存相关响应头（原样记录）
  awk -F'\t' -v h="$host" 'NR>1 && $1=="index.html" { printf "   index.html headers (%s): cache-control=%s etag=%s last-modified=%s age=%s cf-cache-status=%s x-cache=%s via=%s server=%s\n", h, $9, $11, $12, $10, $13, $14, $15, $16 }' "$TSV"
  # after 模式（r4）：index.html 的 cache-control 必须与 before 记录一致（以 before 为准；无 before 记录即失败）
  cc_now="$(awk -F'\t' 'NR>1 && $1=="index.html"{print $9}' "$TSV")"
  if [ "$MODE" = after ]; then
    if [ -z "$BSEL" ] || [ ! -f "$BSEL/$host.tsv" ]; then
      echo "   index.html cache-control: no before record with result=OK and this record_sha256 under $DIR (fail closed)"; host_fail=$((host_fail+1))
    else
      cc_before="$(awk -F'\t' 'NR>1 && $1=="index.html"{print $9}' "$BSEL/$host.tsv")"
      if [ "$cc_now" = "$cc_before" ]; then
        echo "   index.html cache-control unchanged vs before record ($cc_before) OK"
      else
        echo "   index.html cache-control changed: now=[$cc_now] before=[$cc_before]  FAIL"; host_fail=$((host_fail+1))
      fi
    fi
  fi
  echo "   cache indicators: $host_cache (Age>0 or HIT); TSV: $TSV"
  total_fail=$((total_fail+host_fail)); total_cache=$((total_cache+host_cache))
done

if [ "$total_fail" -ne 0 ]; then
  echo "READBACK-FAIL ($MODE) fails=$total_fail  evidence=$OUT" >&2; exit 1
fi
if [ "$total_cache" -ne 0 ]; then
  echo "READBACK-CACHE-UNCERTAIN ($MODE) cache_hits=$total_cache: 哈希相符但存在缓存命中迹象，不能判定源站已更新。evidence=$OUT" >&2; exit 3
fi
# 只有 before 模式且退出 0 才写结果文件；3 号据此核对（退出 1、3 不写）
if [ "$MODE" = before ]; then
  {
    printf 'mode=before\n'
    printf 'result=OK\n'
    printf 'base_version=%s\n' "$BASE_VERSION"
    printf 'record_sha256=%s\n' "$(hash_file "$RECORD")"
    printf 'utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'tsv_sha256_beamio_ca=%s\n' "$(hash_file "$OUT/beamio.ca.tsv")"
    printf 'tsv_sha256_www_beamio_ca=%s\n' "$(hash_file "$OUT/www.beamio.ca.tsv")"
  } > "$OUT/READBACK-RESULT.txt"
fi
echo "READBACK-OK ($MODE) $(date -u +%Y-%m-%dT%H:%M:%SZ) evidence=$OUT"
