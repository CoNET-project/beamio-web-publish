#!/usr/bin/env bash
# 官网网页发布 · 第 2 步（S2）：目标服务器从 GitHub 全新克隆冻结提交并构建（不改线上）。
# V1-r9 草稿（2026-12-06）。基线：2-server-build-r7.sh（r7 原件不改，新件另存）。
# r4 修订（依据独审 REVIEW-web-publish-scripts-20261205.md）：
#   B-1 QA 报告核对改用检查器真实字段（verdict、commit、tree、tool/list sha256、totalHits、hitsByGate、pgp.explicitFalse、scripts.issues）；字段缺失或类型不符一律 BUILD-BLOCKED。
#   B-2 负控在 accept 模式强制成立，两条都必须通过：①自包含变异负控（在冻结提交的临时本地提交中植入一处名单内 QA 标识符，用冻结提交自带清单运行，须报告 FAIL 且命中植入点）；②祖先负控（发布记录给出的 NEGCTL_ANCESTOR_COMMIT 须为冻结提交的严格祖先，用冻结提交自带检查器与清单只读扫描其树，命中数须等于 NEGCTL_EXPECTED_HITS）。负控报告哈希写入 BUILD-ACCEPTED。
#   B-3 发布记录升为 26 键（新增 BASE_PUBLISH_COUNT；另加 NEGCTL_ANCESTOR_COMMIT、NEGCTL_EXPECTED_HITS，见 B-2 祖先负控）；审核人输入中，前三者仅核格式，后两者作为负控断言比对。
#   S-1 说明更正：B1 冻结提交的 package.json 第 75 行 prebuild:react 含 vendor SDK ci --ignore-scripts 与 build，第 76 行 build:react 含 worker、ws、retired-domain 三项守卫。本脚本仍显式执行 SDK 步骤与 worker、ws 两项只读守卫，属幂等重复，无害且 fail-closed。
#   S-2 删除删 .map 之前的 retired-domain 检查，只保留删除之后的一次。
#   S-3 参数格式错误统一 exit 2。
#   S-4 --capture 必须带 --run。
#   r5 修订（协调 PM 答复 r4）：S-5 采纳。accept 模式须核 PUBLISH_COUNT 等于构建得到的 filtered 清单行数（事实比对；空或非数字一律 BUILD-BLOCKED）。
#     这是对 O1 的有意修正：仅 PUBLISH_COUNT 做事实比对，其余审核人输入键仍只核格式；capture 不输出也不比对该键。
#   r6 修订（协调 PM 答复 r5 复核）：R-2 BUILD-ACCEPTED 中 qa_tool_sha256、qa_list_sha256 去重（字段名不变，仅由 QA 摘要输出一次）；用法文字版本更正为 r6。
#     R-1 集成用例（冻结提交自带恒 PASS 检查器；npm ci 之后工作树检查器或清单被替换）已补测；脚本防线沿用 r5：工作树副本须与冻结 blob 逐字节一致（QA 门之前核对），恒 PASS 检查器由自包含负控拦截。
#   取消 r3 的 --negctl（负控改为 accept 强制的自包含变异负控）；可选的 --negctl-commit 未实现（独审称非必需）。
#   r7 修订（独审 REVIEW-checker-v6-20261205 §7 / E11）：
#     B-1 冻结源码 QA 检查不再运行冻结树内的检查器。检查器与清单取自冻结提交的 blob，sha 须等于钉死值，复制到冻结树之外的 $REL_DIR/qa-tool/ 后运行；正式检查不带 --list。
#     B-2 冻结提交内 scripts/qa-freeze-check.js 与 scripts/qa-identifier-list.json 的 sha 须等于钉死值，否则 BUILD-BLOCKED。
#     §7-3 报告核对：verdict、commit、tree、tool/list sha256、list.source 为 export、totalHits、pathHits.total、gateCount 与 hitsByGate、pgp.explicitFalse、scripts／exempt／list／scan 各类 issues 为空、filesByRoot（各根 > 0 且不低于基线）、binarySkipped（文件、大小、sha256 集合与钉死集合相等，新增或变化须人工复核）。
#     §7-4 祖先负控：祖先须为钉死的 e66735a8（记录键必须相等）；用钉死清单以 --list 只读扫描，须 FAIL 且 totalHits == 2156、pathHits.total == 81、scripts.issues == 7、hitsByRoot、filesByRoot、hitsByGate 与实测精确相等。
#     自包含负控同样改用 qa-tool 副本运行（不带 --list），报告须 list.source 为 export。
#     filesByRoot 基线与 binarySkipped 钉死集合取自 B1+v6 合并模拟（未推送，本地提交 e7e6cbca）的实测值，属临时钉定；B1 实际冻结提交产生后须按独审规则重钉。
#     §7-4 说明：独审表中 vendor/conet-chat-sdk/scripts 为 22，本次对 e66735a8 实测为 23（git ls-tree 同为 23），以实测为准。
#   r9 修订（PM 2026-12-06 裁定；独审 REVIEW-web-publish-r7-20261206 B1、N1、N5 与 J163）：
#     绑定冻结提交：QA_FROZEN_COMMIT_PIN=76a391727f124810d47b48b0348a3fe1034059bd（origin/main 已推送）。--commit 不等于该值即 usage 错误（exit 2）。
#       e7e6cbca 为模拟合并，不存在于 beamio-UI，已废弃，不再作为冻结候选。
#     B1 删除标签依赖：不再要求 qa-instrumented-0.53.80 标签存在（标签不推送）。祖先负控只用提交哈希 e66735a8…，
#       须为冻结提交的严格祖先（merge-base 校验），用钉死清单以 --list 只读扫描，须 FAIL 且 totalHits 2156、pathHits 81、scripts.issues 7 及三个分布与实测精确相等。
#     N1 filesByRoot 基线按 74c7e8f0 的 v6 实测重钉：root 10、vendor 顶层 5、src 913、vendor/src 43、public 41、scripts 8、vendor/scripts 23，合计 1043；
#       binarySkipped 20 个（路径、大小、sha256）与实测逐项一致。filesByRoot 仍为下限比对（不低于基线），不因新增文件阻断。
#     N5 祖先负控段缩进统一（无功能变化）。
#     N2 未前移 QA 门（PM 裁定，保持 npm ci 之后）：检查器用 require.resolve('typescript', {paths:[repo]}) 取依赖，见回执判断依据。
#       工作树副本与冻结 blob 逐字节核对仍在 QA 门之前。
# 源只来自 GitHub 公共仓库的指定完整提交（禁止上传本机构建件、源码、依赖或预构建产物）。
# 脚本不内置任何版本或发布哈希：预期值只来自参数和冻结记录（--record），或由 --capture 产出待审的预期值。
#   本版增补：构建得到的 manifest.json 的 sha256 须等于记录键 MANIFEST_DISK_SHA（accept 早门，列入 derived_compared；capture 亦须存在该文件）。
#   本版修订（记录送达核对）：accept 模式新增必填参数 --record-sha256 <64 位小写哈希>。读取记录内容、克隆与任何构建动作之前，
#     先对 --record 文件求 sha256 并与该参数比对；不等即 BUILD-BLOCKED（exit 1），不建构建目录。参数缺失或格式不对为用法错误（exit 2）；
#     --capture 不接受该参数（exit 2）。记录只作为纯数据文件核对，本脚本从不执行记录内容。
# 冻结提交必须含 scripts/qa-freeze-check.js 与 scripts/qa-identifier-list.json；缺任一即 BUILD-BLOCKED。
#
# 用法：
#   2-server-build-r9.sh --commit <40位完整提交> --version <x.y.z> --record <26键冻结记录> --record-sha256 <64位小写哈希> [--run <编号>]
#   2-server-build-r9.sh --commit <40位完整提交> --version <x.y.z> --run <编号> --capture
#     --capture 必须带 --run（否则其目录名与 accept 目录冲突，accept 会被拒绝）。
#     --capture 只产出待审的构建派生键（out/CAPTURED-values.txt，11 键），不写 BUILD-ACCEPTED，不构成通过。
#     须人工合并 15 个审核人输入键成 26 键记录后才可 accept。同一提交的双构建比对：用不同 --run 各跑一次。
#   accept 模式下目录已存在即拒绝（须移走或换 --run）。
#
# 通过时写出 out/BUILD-ACCEPTED.txt。任一门不过：本次目录移到 *.failed-<UTC>（证据保留），不改预期值。
# 已知现状（未改变，由项目方决定是否接受）：根目录 npm ci 未加 --ignore-scripts，依赖的生命周期脚本会以 peter 身份运行。
# 状态：V1-r9 草稿（E11 落实；绑定 74c7e8f0，祖先负控只用提交哈希，filesByRoot 按 74c7e8f0 实测重钉），未执行。
set -euo pipefail
umask 022
export LC_ALL=C TZ=UTC
export PATH="$HOME/toolchains/node-v22.23.3-linux-x64/bin:$PATH"

# ---- 固定常量（工具链与仓库地址；不含任何发布版本或哈希）----
NODE_PIN=v22.23.3
NPM_PIN=10.9.9
REPO_URL=https://github.com/CoNET-project/beamio-UI.git
STRICT_RE='^[0-9a-f]{64}  \./[A-Za-z0-9._/-]+$'
# ---- r7：QA 检查器与清单钉死值（独审 §7，B-1、B-2）与负控钉死值（§7-4）----
# 检查器与清单以冻结提交 blob 为准；sha 必须等于下列钉死值，复制到冻结树之外的 $REL_DIR/qa-tool/ 后运行，且正式检查不带 --list。
QA_FROZEN_COMMIT_PIN=76a391727f124810d47b48b0348a3fe1034059bd
QA_TOOL_SHA_PIN=9f4e0317a5f79f5b433941b59d02fadfe0d0b2f13d1d956716b660aaf0bc5905
QA_LIST_SHA_PIN=afe7b512bc13fcc027febb6714e6d39449b51740d700e0f0db7f071e6e78d623
QA_ANC_COMMIT_PIN=e66735a87566f324583277048e1b20583a19f2eb
QA_ANC_HITS_PIN=2156

COMMIT=""; VERSION=""; RECORD=""; RECORD_SHA256=""; RUN=""; MODE=accept
REL_DIR=""; CREATED=0; PRIV_DIR=""; REC_COPY=""
NEG_NOTE="not run (capture mode)"; NEG_COMMIT=""; PLANT_FILE=""; PLANT_ID=""; NEG_REPORT_SHA=""
NEGCTL_ANCESTOR_COMMIT=""; NEGCTL_EXPECTED_HITS=""; ANC_NOTE=""; ANC_REPORT_SHA=""

on_exit() {
  rc=$?
  # 记录副本只由本脚本创建：退出时只删除该副本文件及其私有目录（rmdir 仅删空目录，不删其他内容）。
  if [ -n "$REC_COPY" ]; then rm -f "$REC_COPY" || true; fi
  if [ -n "$PRIV_DIR" ]; then rmdir "$PRIV_DIR" 2>/dev/null || true; fi
  if [ "$rc" -ne 0 ] && [ "$CREATED" -eq 1 ] && [ -d "$REL_DIR" ] && [ ! -f "$REL_DIR/out/BUILD-ACCEPTED.txt" ]; then
    failed="$REL_DIR.failed-$(date -u +%Y%m%dT%H%M%SZ)"
    mv "$REL_DIR" "$failed"
    echo "BUILD-FAILED: 本次目录已移至 $failed（证据保留）；修正后须以新的目录重跑。" >&2
  fi
  exit $rc
}
trap on_exit EXIT

fail() { echo "BUILD-BLOCKED: $*" >&2; exit 1; }
usage() {
  cat >&2 <<'EOF'
用法：
  2-server-build-r9.sh --commit <40位完整提交> --version <x.y.z> --record <26键冻结记录> --record-sha256 <64位小写哈希> [--run <编号>]
  2-server-build-r9.sh --commit <40位完整提交> --version <x.y.z> --run <编号> --capture
EOF
  exit 2
}
sha_of() { sha256sum "$1" | awk '{print $1}'; }
# 干净环境：只保留 PATH、HOME 与区域设置，不继承 REACT_APP_*、PUBLIC_URL、BUILD_PATH、CI、GENERATE_SOURCEMAP、GIT_*、BEAMIO_BUILD_VARIANT
clean() { env -i HOME="$HOME" PATH="$PATH" LC_ALL=C TZ=UTC "$@"; }
gitc() { env -i HOME="$HOME" PATH="$PATH" LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }
# 带额外环境变量的 git（仅负控使用临时索引与临时提交；不改冻结提交与工作树）
gitenv() { env -i HOME="$HOME" PATH="$PATH" LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "$@"; }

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

# ---- 参数 ----
while [ $# -gt 0 ]; do
  case "$1" in
    --commit)  [ $# -ge 2 ] || usage; COMMIT="$2";  shift 2 ;;
    --version) [ $# -ge 2 ] || usage; VERSION="$2"; shift 2 ;;
    --record)  [ $# -ge 2 ] || usage; RECORD="$2";  shift 2 ;;
    --record-sha256) [ $# -ge 2 ] || usage; RECORD_SHA256="$2"; shift 2 ;;
    --run)     [ $# -ge 2 ] || usage; RUN="$2";     shift 2 ;;
    --capture) MODE=capture; shift ;;
    -h|--help) usage ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || usage_fail "--commit must be a full 40-character lowercase commit SHA"
[ "$COMMIT" = "$QA_FROZEN_COMMIT_PIN" ] || usage_fail "--commit must be the pinned frozen commit $QA_FROZEN_COMMIT_PIN (r10)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || usage_fail "--version must be x.y.z"
[ -z "$RUN" ] || [[ "$RUN" =~ ^[A-Za-z0-9._-]+$ ]] || usage_fail "--run may contain only letters, digits, dot, underscore and dash"
if [ "$MODE" = capture ]; then
  [ -z "$RECORD" ] || usage_fail "--capture and --record are mutually exclusive"
  [ -z "$RECORD_SHA256" ] || usage_fail "--record-sha256 is not allowed with --capture"
  [ -n "$RUN" ] || usage_fail "--capture requires --run <编号> (otherwise its directory name collides with the accept directory)"
else
  [ -n "$RECORD" ] || usage_fail "--record <26-key frozen record> is required (--capture only produces values for review)"
  [ -f "$RECORD" ] || usage_fail "record file not found"
  [ -n "$RECORD_SHA256" ] || usage_fail "--record-sha256 <64 lowercase hex> is required with --record (the sha256 registered for this record)"
  [[ "$RECORD_SHA256" =~ ^[0-9a-f]{64}$ ]] || usage_fail "--record-sha256 must be 64 lowercase hexadecimal characters"
  [ ! -L "$RECORD" ] || usage_fail "record is a symlink: $RECORD"
fi

# ---- 记录副本与 sha256 门（早于克隆与任何构建动作）----
# 记录只读一次：门处把 --record 复制到脚本私有临时目录（不在 REL_DIR 内；门不过时不建构建目录），
# 之后 load_record 与 BUILD-ACCEPTED 一律只用该副本。副本 sha256 不等于 --record-sha256 即 BUILD-BLOCKED：记录内容不被解析。
if [ "$MODE" = accept ]; then
  PRIV_DIR="$(mktemp -d "${TMPDIR:-/tmp}/beamio-rec.XXXXXXXX")" || fail "cannot create a private temp directory for the record copy"
  REC_COPY="$PRIV_DIR/${RECORD##*/}"
  (umask 077; cp -- "$RECORD" "$REC_COPY") || fail "record cannot be copied: $RECORD"
  chmod 400 "$REC_COPY"
  REC_FILE_SHA="$(sha_of "$REC_COPY")" || fail "record copy cannot be read for sha256"
  [ "$REC_FILE_SHA" = "$RECORD_SHA256" ] || fail "record sha256 differs from --record-sha256 (record not parsed; no build directory created): actual=$REC_FILE_SHA expected=$RECORD_SHA256"
  echo "RECORD-SHA256-OK $REC_FILE_SHA"
fi

# ---- 发布记录：1–5 号共用的 26 键，唯一的预期值来源 ----
# accept 模式读取记录：共用块逐键、逐格式校验（缺键/多键/未知键/重复/格式错误均 exit 2，发生在克隆之前）。
# 构建派生键（VERSION COMMIT TREE PARENT LOCK_ROOT_SHA LOCK_SDK_SHA RAW_SHA FILTERED_SHA NEW_MAIN NEW_MAIN_SHA NEW_INDEX_SHA）
# 在下方与构建实际值逐一比对；其余 13 键为审核人输入，此处只做格式校验。
# 参数 COMMIT、VERSION 先保存；记录读入后两者须与参数一致，随后恢复为参数值，避免被记录覆盖。
ARG_COMMIT="$COMMIT"; ARG_VERSION="$VERSION"
if [ "$MODE" = accept ]; then
  load_record "$REC_COPY"
  [ "$COMMIT" = "$ARG_COMMIT" ] || fail "record COMMIT differs from --commit"
  [ "$VERSION" = "$ARG_VERSION" ] || fail "record VERSION differs from --version"
fi
COMMIT="$ARG_COMMIT"; VERSION="$ARG_VERSION"

# 比对：accept 模式下实际值必须等于冻结记录；capture 模式只记录，不比对
# ---- EXPECT BEGIN ----
expect() {
  if [ "$MODE" = accept ]; then
    [ "$2" = "$3" ] || fail "$1 differs from the frozen record: actual=$2 expected=$3"
  fi
}
# ---- EXPECT END ----

# ---- 目录与环境 ----
REL_DIR="$HOME/claudeTemp/release-${VERSION}-${COMMIT:0:10}${RUN:+-$RUN}"
[ "$(id -un)" = peter ] || fail "must run as peter"
[ "$(node -v)" = "$NODE_PIN" ] || fail "node $(node -v) is not $NODE_PIN"
[ "$(npm -v)" = "$NPM_PIN" ] || fail "npm $(npm -v) is not $NPM_PIN"
[ ! -e "$REL_DIR" ] || fail "release dir exists; refuse reuse (move it aside or use another --run): $REL_DIR"
mkdir -p "$REL_DIR/out"
CREATED=1

# git 版本断言（GIT_CONFIG_GLOBAL 隔离需要 2.32 以上）
gv="$(gitc --version | awk '{print $3}')"
awk -v v="$gv" 'BEGIN{ sub(/[^0-9.].*$/,"",v); n=split(v,a,"."); ok=(a[1]>2)||(a[1]==2&&a[2]>=32); exit !ok }' || fail "git $gv is below 2.32 (GIT_CONFIG_GLOBAL isolation requires it)"
echo "GIT-OK git $gv >= 2.32"

# ---- 克隆与核对冻结提交 ----
echo "[$(date -u +%H:%M:%SZ)] clone from GitHub (public, read-only) and check out the frozen commit"
gitc clone --no-checkout "$REPO_URL" "$REL_DIR/src" > "$REL_DIR/out/clone.log" 2>&1
cd "$REL_DIR/src"
gitc checkout --detach "$COMMIT" >> "$REL_DIR/out/clone.log" 2>&1
[ "$(gitc remote get-url origin)" = "$REPO_URL" ] || fail "origin is not the expected public repository"
[ "$(gitc rev-parse HEAD)" = "$COMMIT" ] || fail "HEAD mismatch"
# r9（B1）：不要求标签；祖先负控以提交哈希为准，见下方祖先负控段。
TREE_ACT="$(gitc rev-parse 'HEAD^{tree}')"
PARENT_ACT="$(gitc rev-parse 'HEAD^')"
expect "TREE" "$TREE_ACT" "${TREE:-}"
expect "PARENT" "$PARENT_ACT" "${PARENT:-}"
[ "$(node -p "require('./package.json').version")" = "$VERSION" ] || fail "package.json version is not $VERSION"
[ -z "$(gitc status --porcelain)" ] || fail "fresh checkout is not clean"
[ -f package-lock.json ] && [ -f vendor/conet-chat-sdk/package-lock.json ] || fail "lock file missing"
sha256sum package-lock.json vendor/conet-chat-sdk/package-lock.json > "$REL_DIR/out/locks.sha256"
LOCK_ROOT_ACT="$(sha_of package-lock.json)"
LOCK_SDK_ACT="$(sha_of vendor/conet-chat-sdk/package-lock.json)"
expect "root lock" "$LOCK_ROOT_ACT" "${LOCK_ROOT_SHA:-}"
expect "SDK lock" "$LOCK_SDK_ACT" "${LOCK_SDK_SHA:-}"

echo "[$(date -u +%H:%M:%SZ)] npm ci (root lock, --legacy-peer-deps)"
clean npm ci --legacy-peer-deps --no-audit --no-fund > "$REL_DIR/out/npm-ci.log" 2>&1

# ---- 冻结提交必需文件（B1：两项；scripts/qa-variant.js 从未提交，不要求）----
# ---- QA FILES BEGIN ----
for qf in scripts/qa-freeze-check.js scripts/qa-identifier-list.json; do
  [ -f "$qf" ] || fail "frozen commit lacks $qf (QA gate cannot run; BUILD-BLOCKED)"
done
# ---- QA FILES END ----
# QA 检查器与清单以冻结提交内的 blob 为准；工作树副本必须逐字节一致（防止工作树被替换）
for qf in scripts/qa-freeze-check.js scripts/qa-identifier-list.json; do
  gitc cat-file -e "$COMMIT:$qf" 2>/dev/null || fail "frozen commit tree lacks $qf (BUILD-BLOCKED)"
done
QA_TOOL_ACT="$(gitc show "$COMMIT:scripts/qa-freeze-check.js" | sha256sum | awk '{print $1}')"
QA_LIST_ACT="$(gitc show "$COMMIT:scripts/qa-identifier-list.json" | sha256sum | awk '{print $1}')"
[ "$(sha_of scripts/qa-freeze-check.js)" = "$QA_TOOL_ACT" ] || fail "working-tree QA checker differs from the frozen commit blob"
[ "$(sha_of scripts/qa-identifier-list.json)" = "$QA_LIST_ACT" ] || fail "working-tree QA identifier list differs from the frozen commit blob"
# B-2：冻结提交内两个豁免文件的 sha 须等于钉死值（检查器与清单本身）
[ "$QA_TOOL_ACT" = "$QA_TOOL_SHA_PIN" ] || fail "frozen commit checker is not the pinned checker (B-2): sha ${QA_TOOL_ACT}, pinned ${QA_TOOL_SHA_PIN}"
[ "$QA_LIST_ACT" = "$QA_LIST_SHA_PIN" ] || fail "frozen commit identifier list is not the pinned list (B-2): sha ${QA_LIST_ACT}, pinned ${QA_LIST_SHA_PIN}"
# B-1：从冻结提交 blob 复制到冻结树之外的 qa-tool 目录，复制后再核钉死值；此后只运行该副本，不运行冻结树内文件
QA_TOOL_DIR="$REL_DIR/qa-tool"
rm -rf "$QA_TOOL_DIR"; mkdir -p "$QA_TOOL_DIR"
gitc show "$COMMIT:scripts/qa-freeze-check.js" > "$QA_TOOL_DIR/qa-freeze-check.js"
gitc show "$COMMIT:scripts/qa-identifier-list.json" > "$QA_TOOL_DIR/qa-identifier-list.json"
[ "$(sha_of "$QA_TOOL_DIR/qa-freeze-check.js")" = "$QA_TOOL_SHA_PIN" ] || fail "copied checker sha differs from the pinned value (B-1)"
[ "$(sha_of "$QA_TOOL_DIR/qa-identifier-list.json")" = "$QA_LIST_SHA_PIN" ] || fail "copied identifier list sha differs from the pinned value (B-1)"

# ---- 冻结源码 QA 检查：构建之前；只读导出的冻结提交；不读 build/ 与任何 ZIP ----
echo "[$(date -u +%H:%M:%SZ)] frozen-source QA check (before build; exported commit only; no build/, no ZIP)"
QA_OUT="$REL_DIR/out/qa-freeze-check.json"
clean GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 node "$QA_TOOL_DIR/qa-freeze-check.js" --commit "$COMMIT" --repo "$REL_DIR/src" --workdir "$REL_DIR/qa-export" --out "$QA_OUT" > "$REL_DIR/out/qa-freeze-check.log" 2>&1 \
  || fail "frozen-source QA check did not pass (exit $?); see out/qa-freeze-check.log"

# ---- 报告核对：字段与检查器真实输出一致；缺字段或类型不符一律 BLOCKED（退出 1）----
cat > "$REL_DIR/out/qa-verify.js" <<'JS'
'use strict'
// 核对 qa-freeze-check.js 的 JSON 报告（字段名取自检查器 scripts/qa-freeze-check.js 的真实输出，checker-scope v6）。
// r7（独审 §7-3）：list.source、pathHits、各类 issues、filesByRoot 基线、binarySkipped 钉死集合。
const fs = require('fs')
const [reportPath, commit, tree, toolSha, listSha] = process.argv.slice(2)
const PIN_TOOL = '9f4e0317a5f79f5b433941b59d02fadfe0d0b2f13d1d956716b660aaf0bc5905'
const PIN_LIST = 'afe7b512bc13fcc027febb6714e6d39449b51740d700e0f0db7f071e6e78d623'
// filesByRoot 基线（74c7e8f0 的 v6 实测钉定，见文件头 r9 说明）：每根须 > 0 且不低于基线
const FILES_BASE = {"(root)":10,"vendor/conet-chat-sdk (top)":5,"src":913,"vendor/conet-chat-sdk/src":43,"public":41,"scripts":8,"vendor/conet-chat-sdk/scripts":23}
// binarySkipped 钉死集合：文件、大小、sha256 须完全相等（新增或变化须人工复核）
const BINARY_PINS = [{"file":"public/SS1.png","size":673999,"sha256":"e9dd0ca4c793d753f003f3cb32ac9be63ce489284ecbd47286399888be86d968"},{"file":"public/SS2.png","size":641481,"sha256":"49baea74ac148e1a901a554e69be908a2e21a8d44121ad80d54546d2f50b0fba"},{"file":"public/SS3.png","size":608528,"sha256":"6f80284855e43e75ac3c1bdc168d7ff3fd1b7be8771ca5cad6b9a1ad0930d91d"},{"file":"public/assets/auto.png","size":2768,"sha256":"e30b1818b056ec82fa2d0381c19c6791b19c36680ecac4d7f19f6067ca9d412d"},{"file":"public/assets/clapping-hands.png","size":11046,"sha256":"a5d595cadbbbf80baf82ec46ad99aca43c448e6904dfd4db4228a9ba4b4479fe"},{"file":"public/assets/congrats-card-top.png","size":752488,"sha256":"53c2b8147833b9f0d648437b177bab36a9846018d66bb1eb7946969126fd6967"},{"file":"public/assets/global.png","size":812,"sha256":"9fa636c7a98fd73d082d37484f7fc88901ee853f7fbbb09a388d832fbb240cab"},{"file":"public/assets/left.png","size":198,"sha256":"fc38799ec9d96839ee862cc7a6b92de0f751273afa254b71e6a0949f085a3936"},{"file":"public/assets/loading-ring.png","size":9411,"sha256":"c36e2723430328e7cbe89fa37dff19f39d05d8f822458f1f95c59774d007100a"},{"file":"public/assets/not-power.png","size":10550,"sha256":"02f8745355117c8853de5c8e3e18a5c5399676f5538690f93d229b788e6c8bb5"},{"file":"public/assets/power.png","size":124343,"sha256":"ed3082a9c6d9695828b59e560b6be49c9107b6b011f1d83988f6512239fe4b54"},{"file":"public/assets/right.png","size":193,"sha256":"5af5fee3dcb2291127139d99da2ef5050eb8eb2af16c50ce31a1ef75ec983812"},{"file":"public/assets/silent-pass-logo-grey.png","size":13906,"sha256":"4ab97b5c4b585ff41330f5a8dad1126995b6cf798bc8af25480e77b093122d34"},{"file":"public/beamio-call-mark.png","size":14971,"sha256":"3e26a9c3c697c56ff32944d3184d6cd2af910ada950e0c027946e17fe436cef6"},{"file":"public/beamio-launch.png","size":310392,"sha256":"449544224e694997cb0a3536c3b7cc7e1d3b04ae72c39cff0526836bf6450fe2"},{"file":"public/favicon.ico","size":180272,"sha256":"5502cde8f530bcd98bce1ae2afff25fb26e0a906d10ef00870f22acff64c62d5"},{"file":"public/logo192.png","size":67684,"sha256":"c9d63b492204dcdd2db5f483f97c65353b9adbf642b3ad51fdf3d8eca7d2edd0"},{"file":"public/logo512-maskable.png","size":310392,"sha256":"449544224e694997cb0a3536c3b7cc7e1d3b04ae72c39cff0526836bf6450fe2"},{"file":"public/logo512.png","size":310392,"sha256":"449544224e694997cb0a3536c3b7cc7e1d3b04ae72c39cff0526836bf6450fe2"},{"file":"public/onboard-hero-city.png","size":421465,"sha256":"c3f4939aa70279c93f264b94aeb22660aa1065a5203e6caa8927a2aeb4bb66de"}]
const bad = []
const need = (ok, msg) => { if (!ok) bad.push(msg) }
const isObj = (x) => x !== null && typeof x === 'object' && !Array.isArray(x)
const keyOf = (x) => [x.file, x.size, x.sha256].join('|')
let r
try { r = JSON.parse(fs.readFileSync(reportPath, 'utf8')) } catch (e) { console.error('QA-SUMMARY-FAIL: report unreadable: ' + e.message); process.exit(1) }
need(isObj(r), 'report is not an object')
if (bad.length) { console.error('QA-SUMMARY-FAIL: ' + bad.join('; ')); process.exit(1) }
need(toolSha === PIN_TOOL && listSha === PIN_LIST, 'shell-computed checker or list sha differs from the pinned values')
need(r.verdict === 'PASS', 'verdict is not PASS: ' + r.verdict)
need(r.commit === commit, 'report commit differs from --commit')
need(r.tree === tree, 'report tree differs from the frozen commit tree')
need(isObj(r.tool) && r.tool.sha256 === PIN_TOOL, 'report tool sha256 differs from the pinned checker (B-1)')
need(isObj(r.list) && r.list.sha256 === PIN_LIST, 'report list sha256 differs from the pinned identifier list (B-1)')
need(isObj(r.list) && r.list.source === 'export', 'report list.source is "' + (isObj(r.list) ? r.list.source : '') + '", not export (a --list report is not a formal check)')
need(isObj(r.list) && Number.isInteger(r.list.gateCount) && r.list.gateCount > 0, 'list gateCount missing or zero')
need(typeof r.filesScanned === 'number' && r.filesScanned > 0, 'filesScanned missing or zero (nothing scanned)')
need(r.totalHits === 0, 'totalHits must be 0, got ' + r.totalHits)
need(isObj(r.hitsByGate) && isObj(r.list) && Object.keys(r.hitsByGate).length === r.list.gateCount && Object.values(r.hitsByGate).every((v) => v === 0), 'hitsByGate missing, incomplete, or not all zero')
need(isObj(r.pathHits) && r.pathHits.total === 0, 'pathHits.total must be 0, got ' + (isObj(r.pathHits) ? r.pathHits.total : 'missing'))
need(isObj(r.pgp) && r.pgp.explicitFalse === true, 'pgp.explicitFalse is not true')
need(isObj(r.scripts) && Array.isArray(r.scripts.issues) && r.scripts.issues.length === 0, 'scripts.issues missing or not empty')
need(isObj(r.exempt) && Array.isArray(r.exempt.issues) && r.exempt.issues.length === 0, 'exempt.issues missing or not empty')
need(Array.isArray(r.list_issues) && r.list_issues.length === 0, 'list_issues missing or not empty')
need(Array.isArray(r.scanIssues) && r.scanIssues.length === 0, 'scanIssues missing or not empty')
need(isObj(r.filesByRoot), 'filesByRoot missing')
if (isObj(r.filesByRoot)) for (const k of Object.keys(FILES_BASE)) {
  const v = r.filesByRoot[k]
  need(typeof v === 'number' && v > 0, 'filesByRoot[' + k + '] missing or zero')
  need(typeof v === 'number' && v >= FILES_BASE[k], 'filesByRoot[' + k + '] = ' + v + ' is below baseline ' + FILES_BASE[k] + ' (abnormal decrease; human review and re-pin)')
}
need(Array.isArray(r.binarySkipped), 'binarySkipped missing')
if (Array.isArray(r.binarySkipped)) {
  const got = r.binarySkipped.map(keyOf).sort().join('\n')
  const want = BINARY_PINS.map(keyOf).sort().join('\n')
  need(got === want, 'binarySkipped set differs from the pinned set (new or changed binary needs human review)')
}
if (bad.length) { console.error('QA-SUMMARY-FAIL: ' + bad.join('; ')); process.exit(1) }
console.log([
  'qa_verdict=' + r.verdict,
  'qa_commit=' + r.commit,
  'qa_tree=' + r.tree,
  'qa_tool_sha256=' + r.tool.sha256,
  'qa_list_sha256=' + r.list.sha256,
  'qa_list_source=' + r.list.source,
  'qa_gate_count=' + r.list.gateCount,
  'qa_files_scanned=' + r.filesScanned,
  'qa_total_hits=' + r.totalHits,
  'qa_path_hits=' + r.pathHits.total,
  'qa_pgp_explicit_false=' + r.pgp.explicitFalse,
  'qa_script_issues=' + r.scripts.issues.length,
  'qa_exempt_issues=' + r.exempt.issues.length,
  'qa_list_issues=' + r.list_issues.length,
  'qa_scan_issues=' + r.scanIssues.length,
  'qa_files_by_root=' + JSON.stringify(r.filesByRoot),
  'qa_binary_skipped=' + r.binarySkipped.length,
  'qa_checker=node <release>/qa-tool/qa-freeze-check.js --commit <commit> --repo <clone> --workdir <empty dir> --out <json> (blob copy, sha pinned; no --list)',
].join('\n'))

JS
QA_SUMMARY="$REL_DIR/out/qa-summary.txt"
clean node "$REL_DIR/out/qa-verify.js" "$QA_OUT" "$COMMIT" "$TREE_ACT" "$QA_TOOL_ACT" "$QA_LIST_ACT" > "$QA_SUMMARY" 2>&1 \
  || fail "frozen-source QA summary check failed: $(cat "$QA_SUMMARY")"
cat "$QA_SUMMARY"

# ---- 负控（accept 强制）：自包含变异负控 ----
# 在冻结提交之上做一个临时本地提交（只存在于本机对象库，不推送），植入一处名单内 QA 标识符；
# 用冻结提交自带清单运行同一检查器，须报告 FAIL 且命中植入点。负控不依赖任何 QA 完整提交。
if [ "$MODE" = accept ]; then
  echo "[$(date -u +%H:%M:%SZ)] negative control (mandatory in accept): plant one listed QA reference in a local-only commit; expect FAIL at the planted point"
  NEG_DIR="$REL_DIR/qa-negctl"
  mkdir -p "$NEG_DIR"
  PLANT_FILE="$(gitc ls-tree -r --name-only "$COMMIT" | LC_ALL=C sort | grep -E '^(src|vendor/conet-chat-sdk/src)/.*\.(ts|tsx|js|jsx)$' | grep -vE '\.(static\.)?test\.(ts|tsx|js|jsx)$' | grep -v '/__tests__/' | head -n 1 || true)"
  [ -n "$PLANT_FILE" ] || fail "negative control: no scannable source file in the frozen commit"
  PLANT_ID="$(clean node -p "JSON.parse(require('fs').readFileSync('$QA_TOOL_DIR/qa-identifier-list.json','utf8')).exportNames[0]")"
  [ -n "$PLANT_ID" ] && [ "$PLANT_ID" != undefined ] || fail "negative control: identifier list has no exportNames[0]"
  PLANT_MODE="$(gitc ls-tree "$COMMIT" -- "$PLANT_FILE" | awk '{print $1}')"
  gitc show "$COMMIT:$PLANT_FILE" > "$NEG_DIR/plant-original"
  { cat "$NEG_DIR/plant-original"; printf '\nconst __qaNegctlProbe = "%s";\n' "$PLANT_ID"; } > "$NEG_DIR/plant-mutated"
  PLANT_BLOB="$(gitc hash-object -w "$NEG_DIR/plant-mutated")"
  rm -f "$NEG_DIR/index"
  gitenv GIT_INDEX_FILE="$NEG_DIR/index" git -C "$REL_DIR/src" read-tree "$COMMIT"
  gitenv GIT_INDEX_FILE="$NEG_DIR/index" git -C "$REL_DIR/src" update-index --add --cacheinfo "$PLANT_MODE,$PLANT_BLOB,$PLANT_FILE"
  NEG_TREE="$(gitenv GIT_INDEX_FILE="$NEG_DIR/index" git -C "$REL_DIR/src" write-tree)"
  NEG_COMMIT="$(gitenv GIT_AUTHOR_NAME=qa-negctl GIT_AUTHOR_EMAIL=qa-negctl@invalid.local GIT_COMMITTER_NAME=qa-negctl GIT_COMMITTER_EMAIL=qa-negctl@invalid.local git -C "$REL_DIR/src" commit-tree "$NEG_TREE" -p "$COMMIT" -m "local QA negative control (mutation; never pushed)")"
  NEG_OUT="$NEG_DIR/qa-negctl-report.json"
  NEG_RC=0
  clean GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 node "$QA_TOOL_DIR/qa-freeze-check.js" --commit "$NEG_COMMIT" --repo "$REL_DIR/src" --workdir "$NEG_DIR/export" --out "$NEG_OUT" > "$NEG_DIR/negctl.log" 2>&1 || NEG_RC=$?
  [ "$NEG_RC" = 1 ] || fail "negative control: planted QA reference was not reported as FAIL (checker exit $NEG_RC, expected 1); see $NEG_DIR/negctl.log"
  cat > "$REL_DIR/out/negctl-verify.js" <<'JS'
'use strict'
// 核对负控报告：必须 FAIL、命中植入点，且检查器与清单哈希与冻结提交内文件一致（防自证）。
const fs = require('fs')
const [reportPath, negCommit, plantFile, plantId, toolSha, listSha] = process.argv.slice(2)
const bad = []
const need = (ok, msg) => { if (!ok) bad.push(msg) }
const isObj = (x) => x !== null && typeof x === 'object' && !Array.isArray(x)
let r
try { r = JSON.parse(fs.readFileSync(reportPath, 'utf8')) } catch (e) { console.error('NEGCTL-FAIL: report unreadable: ' + e.message); process.exit(1) }
need(isObj(r), 'negctl report is not an object')
if (bad.length) { console.error('NEGCTL-FAIL: ' + bad.join('; ')); process.exit(1) }
need(r.verdict === 'FAIL', 'negctl verdict is not FAIL (planted reference not blocked): ' + r.verdict)
need(r.commit === negCommit, 'negctl report commit differs from the planted commit')
need(isObj(r.tool) && r.tool.sha256 === toolSha, 'negctl tool sha256 differs from the frozen commit checker')
need(isObj(r.list) && r.list.sha256 === listSha, 'negctl list sha256 differs from the frozen commit identifier list')
need(isObj(r.list) && r.list.source === 'export', 'negctl list.source is not export (a --list report cannot prove the planted point)')
need(typeof r.totalHits === 'number' && r.totalHits > 0, 'negctl totalHits is not greater than 0')
need(Array.isArray(r.topFiles) && r.topFiles.some((f) => f && f.file === plantFile && typeof f.total === 'number' && f.total > 0 && Array.isArray(f.samples) && f.samples.some((s) => String(s).includes(plantId))), 'planted point not reported (file or identifier missing from topFiles)')
if (bad.length) { console.error('NEGCTL-FAIL: ' + bad.join('; ')); process.exit(1) }
console.log('negctl_verdict=FAIL negctl_total_hits=' + r.totalHits + ' negctl_planted_file=' + plantFile + ' negctl_planted_id=' + plantId)
JS
  clean node "$REL_DIR/out/negctl-verify.js" "$NEG_OUT" "$NEG_COMMIT" "$PLANT_FILE" "$PLANT_ID" "$QA_TOOL_ACT" "$QA_LIST_ACT" > "$NEG_DIR/negctl-summary.txt" 2>&1 \
    || fail "negative control not satisfied: $(cat "$NEG_DIR/negctl-summary.txt")"
  cat "$NEG_DIR/negctl-summary.txt"
  NEG_REPORT_SHA="$(sha_of "$NEG_OUT")"
  NEG_NOTE="run (accept): planted ${PLANT_FILE} id=${PLANT_ID}; report sha256 ${NEG_REPORT_SHA}"
fi

# ---- 负控（accept 强制）：祖先负控 ----
# 用冻结提交自带的检查器与清单，只读扫描发布记录给出的祖先提交树（git archive 导出到空目录，不改工作树）。
# 该祖先须为冻结提交的严格祖先（merge-base 校验）；命中数须与记录键 NEGCTL_EXPECTED_HITS 完全相等。
if [ "$MODE" = accept ]; then
  ANC_DIR="$REL_DIR/qa-negctl-ancestor"
  mkdir -p "$ANC_DIR"
  [ "$NEGCTL_ANCESTOR_COMMIT" = "$QA_ANC_COMMIT_PIN" ] || fail "ancestor negative control: record NEGCTL_ANCESTOR_COMMIT ${NEGCTL_ANCESTOR_COMMIT} differs from the pinned ${QA_ANC_COMMIT_PIN} (BUILD-BLOCKED)"
  [ "$NEGCTL_EXPECTED_HITS" = "$QA_ANC_HITS_PIN" ] || fail "ancestor negative control: record NEGCTL_EXPECTED_HITS ${NEGCTL_EXPECTED_HITS} differs from the pinned ${QA_ANC_HITS_PIN} (BUILD-BLOCKED)"
  gitc cat-file -e "${NEGCTL_ANCESTOR_COMMIT}^{commit}" 2>/dev/null || fail "ancestor negative control: ${NEGCTL_ANCESTOR_COMMIT} is not in the clone (BUILD-BLOCKED)"
  [ "$NEGCTL_ANCESTOR_COMMIT" != "$COMMIT" ] || fail "ancestor negative control: the ancestor must differ from the frozen commit"
  gitc merge-base --is-ancestor "$NEGCTL_ANCESTOR_COMMIT" "$COMMIT" || fail "ancestor negative control: ${NEGCTL_ANCESTOR_COMMIT} is not an ancestor of the frozen commit (BUILD-BLOCKED)"
  echo "[$(date -u +%H:%M:%SZ)] ancestor negative control: frozen checker and list over ${NEGCTL_ANCESTOR_COMMIT} (read-only export); expect FAIL with totalHits == NEGCTL_EXPECTED_HITS"
  ANC_RC=0
  clean GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 node "$QA_TOOL_DIR/qa-freeze-check.js" --commit "$NEGCTL_ANCESTOR_COMMIT" --repo "$REL_DIR/src" --workdir "$ANC_DIR/export" --list "$QA_TOOL_DIR/qa-identifier-list.json" --out "$ANC_DIR/qa-ancestor-report.json" > "$ANC_DIR/ancestor.log" 2>&1 || ANC_RC=$?
  [ "$ANC_RC" = 1 ] || fail "ancestor negative control: checker exit $ANC_RC (expected 1 = FAIL with hits); see $ANC_DIR/ancestor.log"
  cat > "$REL_DIR/out/negctl-anc-verify.js" <<'JS'
'use strict'
// 祖先负控报告核对（r7，独审 §7-4）：祖先钉死为 e66735a8；--list 使用钉死清单只读扫描；FAIL；命中与分布与实测精确相等。
const fs = require('fs')
const [reportPath, ancCommit, expectedHits, toolSha, listSha] = process.argv.slice(2)
const PIN_TOOL = '9f4e0317a5f79f5b433941b59d02fadfe0d0b2f13d1d956716b660aaf0bc5905'
const PIN_LIST = 'afe7b512bc13fcc027febb6714e6d39449b51740d700e0f0db7f071e6e78d623'
const ANC = 'e66735a87566f324583277048e1b20583a19f2eb'
const HITS = 2156, PATH_HITS = 81, SCRIPT_ISSUES = 7
const HITS_BY_ROOT = {"(root)":28,"vendor/conet-chat-sdk (top)":0,"src":2087,"vendor/conet-chat-sdk/src":24,"public":0,"scripts":4,"vendor/conet-chat-sdk/scripts":13}
const FILES_BY_ROOT = {"(root)":10,"vendor/conet-chat-sdk (top)":5,"src":936,"vendor/conet-chat-sdk/src":43,"public":41,"scripts":8,"vendor/conet-chat-sdk/scripts":23}
const HITS_BY_GATE = {"G01_QA_PREFIX_IDENT":967,"G02_QA_UPPER_CONST":163,"G03_QA_CAMEL_INFIX":251,"G04_BEAMIO_QA_GLOBAL":6,"G05_QA_FLAGS_GLOBAL":1,"G06_VERIFY_TRACE_GLOBAL":3,"G07_BOOT_MARKER":2,"G08_BOOT_TRACE_SWITCH":8,"G09_QA_STATE_TAG":1,"G10_QA_LOCALSTORAGE_KEY":1,"G12_REACT_APP_KEYS":172,"G13_READ_QA_FLAG":1,"G14_QA_EXPORT_NAMES":556,"G15_QA_SEPARATOR_TOKEN":24}
const isObj = (x) => x !== null && typeof x === 'object' && !Array.isArray(x)
const eqObj = (a, b) => isObj(a) && Object.keys(a).length === Object.keys(b).length && Object.keys(b).every((k) => a[k] === b[k])
const bad = []
const need = (ok, msg) => { if (!ok) bad.push(msg) }
let r
try { r = JSON.parse(fs.readFileSync(reportPath, 'utf8')) } catch (e) { console.error('ANCESTOR-FAIL: report unreadable: ' + e.message); process.exit(1) }
need(isObj(r), 'ancestor report is not an object')
if (bad.length) { console.error('ANCESTOR-FAIL: ' + bad.join('; ')); process.exit(1) }
need(ancCommit === ANC && r.commit === ANC, 'ancestor commit is not the pinned ' + ANC + ' or report commit differs')
need(toolSha === PIN_TOOL && listSha === PIN_LIST, 'shell-computed checker or list sha differs from the pinned values')
need(r.verdict === 'FAIL', 'ancestor verdict is not FAIL: ' + r.verdict)
need(isObj(r.tool) && r.tool.sha256 === PIN_TOOL, 'ancestor tool sha256 differs from the pinned checker (B-1)')
need(isObj(r.list) && r.list.sha256 === PIN_LIST, 'ancestor list sha256 differs from the pinned identifier list (B-1)')
need(isObj(r.list) && r.list.source === 'arg', 'ancestor list.source must be arg (historical tree has no list; the pinned list is passed by --list)')
need(String(expectedHits) === String(HITS), 'record NEGCTL_EXPECTED_HITS ' + expectedHits + ' is not the pinned ' + HITS)
need(r.totalHits === HITS, 'ancestor totalHits ' + r.totalHits + ' is not the pinned ' + HITS)
need(isObj(r.pathHits) && r.pathHits.total === PATH_HITS, 'ancestor pathHits.total ' + (isObj(r.pathHits) ? r.pathHits.total : 'missing') + ' is not ' + PATH_HITS)
need(isObj(r.scripts) && Array.isArray(r.scripts.issues) && r.scripts.issues.length === SCRIPT_ISSUES, 'ancestor scripts.issues count is not ' + SCRIPT_ISSUES)
need(eqObj(r.hitsByRoot, HITS_BY_ROOT), 'ancestor hitsByRoot differs from the pinned distribution')
need(eqObj(r.filesByRoot, FILES_BY_ROOT), 'ancestor filesByRoot differs from the pinned distribution')
need(eqObj(r.hitsByGate, HITS_BY_GATE), 'ancestor hitsByGate differs from the pinned distribution')
need(Array.isArray(r.list_issues) && r.list_issues.length === 0, 'ancestor list_issues not empty')
need(isObj(r.exempt) && Array.isArray(r.exempt.issues) && r.exempt.issues.length === 0, 'ancestor exempt.issues not empty')
need(Array.isArray(r.scanIssues) && r.scanIssues.length === 0, 'ancestor scanIssues not empty')
if (bad.length) { console.error('ANCESTOR-FAIL: ' + bad.join('; ')); process.exit(1) }
console.log('ancestor_verdict=FAIL ancestor_commit=' + ancCommit + ' ancestor_total_hits=' + r.totalHits + ' ancestor_path_hits=' + r.pathHits.total + ' ancestor_script_issues=' + r.scripts.issues.length + ' expected_hits=' + expectedHits)

JS
  clean node "$REL_DIR/out/negctl-anc-verify.js" "$ANC_DIR/qa-ancestor-report.json" "$NEGCTL_ANCESTOR_COMMIT" "$NEGCTL_EXPECTED_HITS" "$QA_TOOL_ACT" "$QA_LIST_ACT" > "$ANC_DIR/ancestor-summary.txt" 2>&1 \
    || fail "ancestor negative control not satisfied: $(cat "$ANC_DIR/ancestor-summary.txt")"
  cat "$ANC_DIR/ancestor-summary.txt"
  ANC_REPORT_SHA="$(sha_of "$ANC_DIR/qa-ancestor-report.json")"
  ANC_NOTE="run (accept): ancestor ${NEGCTL_ANCESTOR_COMMIT} expected_hits=${NEGCTL_EXPECTED_HITS}; report sha256 ${ANC_REPORT_SHA}"
fi

# ---- SDK 与网页构建：与服务器相同的命令 ----
# 显式 SDK 步骤与 B1 的 prebuild:react 相同，重复执行幂等、无害、fail-closed（见文件头 S-1）。
echo "[$(date -u +%H:%M:%SZ)] vendor SDK ci --ignore-scripts + build (explicit; idempotent with prebuild:react)"
clean npm --prefix vendor/conet-chat-sdk ci --ignore-scripts --no-audit --no-fund > "$REL_DIR/out/npm-ci-sdk.log" 2>&1
clean npm --prefix vendor/conet-chat-sdk run build > "$REL_DIR/out/sdk-build.log" 2>&1

W="$REL_DIR/out/build-web"
BR_SCRIPT="$(clean node -p "require('./package.json').scripts['build:react'] || 'MISSING'")"
[ "$BR_SCRIPT" != MISSING ] || fail "frozen commit has no build:react script"
PREBUILD_REACT="$(clean node -p "require('./package.json').scripts['prebuild:react'] || 'none'")"
echo "[$(date -u +%H:%M:%SZ)] npm run build:react (same command as the server; env: CI=false env=production BUILD_PATH only; GENERATE_SOURCEMAP not set)"
clean CI=false env=production BUILD_PATH="$W" npm run build:react > "$REL_DIR/out/build-web.log" 2>&1

echo "[$(date -u +%H:%M:%SZ)] list .map files (listed only here; deleted after the read-only guards, see below)"
find "$W" -type f -name '*.map' | LC_ALL=C sort > "$REL_DIR/out/maps-deleted.txt"
MAP_COUNT="$(wc -l < "$REL_DIR/out/maps-deleted.txt" | tr -d ' ')"
[ "$MAP_COUNT" -ge 1 ] || fail "V1 recipe expects .map files after build; none found (recipe or build config changed?)"

MAIN_COUNT="$(find "$W/static/js" -maxdepth 1 -type f -name 'main.*.js' | wc -l | tr -d ' ')"
[ "$MAIN_COUNT" = 1 ] || fail "expected exactly one main bundle in static/js, found $MAIN_COUNT"
MAIN_NAME="$(basename "$(find "$W/static/js" -maxdepth 1 -type f -name 'main.*.js')")"
WORKER_COUNT="$(find "$W/static/js" -maxdepth 1 -type f -name 'beamio-chat-gossip-relay.*.chunk.js' | wc -l | tr -d ' ')"
[ "$WORKER_COUNT" = 1 ] || fail "expected exactly one chat worker chunk in static/js, found $WORKER_COUNT"
WORKER_NAME="$(basename "$(find "$W/static/js" -maxdepth 1 -type f -name 'beamio-chat-gossip-relay.*.chunk.js')")"
# V1 配方签名：主 JS 末行保留指向已删 .map 的悬空引用（不改写 JS；若缺失说明沿用了旧口径，立即停止）
[ "$(tail -n 1 "$W/static/js/$MAIN_NAME")" = "//# sourceMappingURL=${MAIN_NAME}.map" ] \
  || fail "V1 signature missing: main bundle last line is not the sourceMappingURL for ${MAIN_NAME}.map (old GENERATE_SOURCEMAP=false recipe suspected; stop)"

echo "[$(date -u +%H:%M:%SZ)] read-only guards on built output while .map files are still present: worker chunks, WebSocket ban"
clean node scripts/check-worker-chunks.js "$W" > "$REL_DIR/out/check-worker.log" 2>&1 || fail "worker chunk guard failed (see out/check-worker.log)"
clean node scripts/check-ws-guard-build.js "$W" > "$REL_DIR/out/check-ws.log" 2>&1 || fail "WebSocket refusal guard failed (see out/check-ws.log)"

echo "[$(date -u +%H:%M:%SZ)] V1 post-build: delete .map files listed in out/maps-deleted.txt only; JS is not rewritten"
while IFS= read -r m; do rm -f -- "$m"; done < "$REL_DIR/out/maps-deleted.txt"
[ -z "$(find "$W" -type f -name '*.map')" ] || fail "map file still present after V1 deletion"

echo "[$(date -u +%H:%M:%SZ)] retired-domain guard on the post-deletion tree (the only run; the published set has no .map)"
clean node scripts/check-retired-domain.js "$W" > "$REL_DIR/out/check-retired-post-map.log" 2>&1 || fail "retired-domain guard failed on the post-deletion tree (see out/check-retired-post-map.log)"

bad_files="$(find "$W" -type f \( -name '*.map' -o -iname '*.zip' \))"
[ -z "$bad_files" ] || fail "map or zip file present in web build: $bad_files"

echo "[$(date -u +%H:%M:%SZ)] web-files.sha256 (all files incl. root update.json; no .map)"
( cd "$W" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum ) > "$REL_DIR/out/web-files.sha256"
RAW_ACT="$(sha_of "$REL_DIR/out/web-files.sha256")"
expect "BUILD-MISMATCH raw manifest" "$RAW_ACT" "${RAW_SHA:-}"
if grep -Eqv "$STRICT_RE" "$REL_DIR/out/web-files.sha256"; then fail "raw manifest has non-standard lines"; fi
grep -v '  \./update\.json$' "$REL_DIR/out/web-files.sha256" > "$REL_DIR/out/web-files.filtered.sha256" || true  # grep -v 无输出时返回 1；空清单由下方 S-5 检查给出 BUILD-BLOCKED
FILTERED_ACT="$(sha_of "$REL_DIR/out/web-files.filtered.sha256")"
FILTERED_LINES="$(wc -l < "$REL_DIR/out/web-files.filtered.sha256" | tr -d ' ')"
# ---- S-5 BEGIN 发布清单行数事实比对（accept 专用）----
check_publish_count() { # 参数：记录的 PUBLISH_COUNT，构建得到的 filtered 清单行数
  local want="$1" got="$2"
  if ! printf '%s' "$got" | grep -Eq '^[1-9][0-9]*$'; then
    echo "BUILD-BLOCKED: filtered manifest line count is empty or malformed: '${got}'" >&2; return 1
  fi
  if [ "$want" != "$got" ]; then
    echo "BUILD-BLOCKED: PUBLISH_COUNT ${want} differs from the filtered manifest line count ${got}" >&2; return 1
  fi
  echo "PUBLISH-COUNT-OK ${got} filtered lines = record PUBLISH_COUNT"
}
# ---- S-5 END ----
if [ "$MODE" = accept ]; then
  check_publish_count "$PUBLISH_COUNT" "$FILTERED_LINES" || exit 1
fi
expect "filtered manifest" "$FILTERED_ACT" "${FILTERED_SHA:-}"
# 根 update.json 哈希不由记录固定（记录键之外）；仅作证据
[ -f "$W/update.json" ] || fail "root update.json missing from web build"
UPDATE_ACT="$(sha_of "$W/update.json")"
INDEX_ACT="$(sha_of "$W/index.html")"
expect "index.html" "$INDEX_ACT" "${NEW_INDEX_SHA:-}"
# ---- MANIFEST BEGIN 磁盘 manifest.json 早门（accept 专用；构建阶段即核对，不等到切换）----
[ -f "$W/manifest.json" ] || fail "build manifest.json missing from web build"
MANIFEST_ACT="$(sha_of "$W/manifest.json")"
expect "manifest.json" "$MANIFEST_ACT" "${MANIFEST_DISK_SHA:-}"
# ---- MANIFEST END ----
expect "main bundle name" "$MAIN_NAME" "${NEW_MAIN:-}"
MAIN_ACT="$(sha_of "$W/static/js/$MAIN_NAME")"
expect "main bundle" "$MAIN_ACT" "${NEW_MAIN_SHA:-}"
WORKER_ACT="$(sha_of "$W/static/js/$WORKER_NAME")"
[ -z "$(gitc -C "$REL_DIR/src" status --porcelain)" ] || fail "source tree dirty after build"

# ---- capture：只输出 11 个构建派生键；证据另文件（不得并入记录）----
# ---- CAPTURE BEGIN ----
if [ "$MODE" = capture ]; then
  cat > "$REL_DIR/out/CAPTURED-values.txt" <<EOF
VERSION=${VERSION}
COMMIT=${COMMIT}
TREE=${TREE_ACT}
PARENT=${PARENT_ACT}
LOCK_ROOT_SHA=${LOCK_ROOT_ACT}
LOCK_SDK_SHA=${LOCK_SDK_ACT}
RAW_SHA=${RAW_ACT}
FILTERED_SHA=${FILTERED_ACT}
NEW_MAIN=${MAIN_NAME}
NEW_MAIN_SHA=${MAIN_ACT}
NEW_INDEX_SHA=${INDEX_ACT}
EOF
  cat > "$REL_DIR/out/CAPTURED-evidence.txt" <<EOF
# 非发布记录键：仅供审核人核对，不得并入发布记录。
# 审核人填写 PUBLISH_COUNT 时参考下列 filtered_line_count（本次构建的发布清单行数）；accept 模式由脚本核对（S-5）。
filtered_line_count=${FILTERED_LINES}
qa_tool_sha256=${QA_TOOL_ACT}
qa_list_sha256=${QA_LIST_ACT}
qa_negctl=${NEG_NOTE}
build_update_json_sha256=${UPDATE_ACT}
worker=${WORKER_NAME} sha256=${WORKER_ACT}
build_react=${BR_SCRIPT}
prebuild_react=${PREBUILD_REACT}
EOF
  echo "CAPTURE-ONLY ${VERSION} commit=${COMMIT} filtered=${FILTERED_ACT} (NOT ACCEPTED; values: $REL_DIR/out/CAPTURED-values.txt)"
  exit 0
fi
# ---- CAPTURE END ----

# ---- 写 BUILD-ACCEPTED 前：副本须仍与登记 sha256 一致；不一致即 BUILD-BLOCKED，不写 BUILD-ACCEPTED ----
REC_COPY_SHA_NOW="$(sha_of "$REC_COPY")" || fail "record copy cannot be read for sha256 before BUILD-ACCEPTED"
[ "$REC_COPY_SHA_NOW" = "$RECORD_SHA256" ] || fail "record copy sha256 differs from --record-sha256 before BUILD-ACCEPTED (no BUILD-ACCEPTED written): actual=$REC_COPY_SHA_NOW expected=$RECORD_SHA256"

cat > "$REL_DIR/out/BUILD-ACCEPTED.txt" <<EOF
BUILD-ACCEPTED ${VERSION}
mode=accept
run=${RUN:-none}
commit=${COMMIT}
tree=${TREE_ACT}
parent=${PARENT_ACT}
record_sha256=${REC_COPY_SHA_NOW}
record_keys=26 (shared with 1-5)
derived_compared=VERSION COMMIT TREE PARENT LOCK_ROOT_SHA LOCK_SDK_SHA RAW_SHA FILTERED_SHA NEW_MAIN NEW_MAIN_SHA NEW_INDEX_SHA MANIFEST_DISK_SHA
review_inputs_format_only=BASE_VERSION BASE_COMMIT10 BASE_MAIN BASE_RAW_SHA BASE_FILTERED_SHA BASE_INDEX_SHA BASE_PUBLISH_COUNT OTA_VER OTA_JSON_SHA OTA_ZIP_NAME OTA_ZIP_SHA
review_inputs_fact_checked=PUBLISH_COUNT (equal to the filtered manifest line count ${FILTERED_LINES}; S-5)
review_inputs_checked_by_negative_control=NEGCTL_ANCESTOR_COMMIT (strict ancestor of the frozen commit) NEGCTL_EXPECTED_HITS (equals the measured ancestor totalHits)
lock_root_sha256=${LOCK_ROOT_ACT}
lock_sdk_sha256=${LOCK_SDK_ACT}
$(cat "$QA_SUMMARY")
qa_negctl_commit=${NEG_COMMIT}
qa_negctl=${NEG_NOTE}
qa_negctl_report_sha256=${NEG_REPORT_SHA}
qa_ancestor_commit=${NEGCTL_ANCESTOR_COMMIT}
qa_ancestor_expected_hits=${NEGCTL_EXPECTED_HITS}
qa_ancestor=${ANC_NOTE}
qa_ancestor_report_sha256=${ANC_REPORT_SHA}
qa_checker_location=${QA_TOOL_DIR} (blob copy outside the frozen tree; sha pinned; formal run without --list)
qa_pinned_tool_sha256=${QA_TOOL_SHA_PIN}
qa_pinned_list_sha256=${QA_LIST_SHA_PIN}
qa_frozen_commit_pin=${QA_FROZEN_COMMIT_PIN}
qa_ancestor_pin=${QA_ANC_COMMIT_PIN} (commit hash; no tag required)
raw_manifest_sha256=${RAW_ACT}
filtered_manifest_sha256=${FILTERED_ACT}
filtered_line_count=${FILTERED_LINES}
build_update_json_sha256=${UPDATE_ACT}
index_sha256=${INDEX_ACT}
main=${MAIN_NAME} sha256=${MAIN_ACT}
worker=${WORKER_NAME} sha256=${WORKER_ACT}
build_react=${BR_SCRIPT}
prebuild_react=${PREBUILD_REACT}
recipe=npm run build:react (same command as the server; env CI=false env=production BUILD_PATH only; GENERATE_SOURCEMAP not set); vendor SDK ci --ignore-scripts + build explicit before the build (idempotent with prebuild:react); read-only worker and WebSocket guards with .map present; .map deleted; check-retired-domain re-run after deletion (out/check-retired-post-map.log)
maps_deleted=${MAP_COUNT} (list: out/maps-deleted.txt); main sourceMappingURL dangling line kept
node=$(node -v) npm=$(npm -v)
utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
echo "BUILD-ACCEPTED ${VERSION} commit=${COMMIT} filtered=${FILTERED_ACT} (matched frozen record; self-contained negative control FAIL at planted point; ancestor hits equal NEGCTL_EXPECTED_HITS)"
