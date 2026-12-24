#!/usr/bin/env bash
#
# 整理 OpenWrt 编译产物（替代 workflow 里的 "Organize and Rename Files" 内联脚本）
#
#   artifact/firmware/   bin/targets 下所有产物，统一加 <Firmware_Name><FILE_DATE>_ 前缀
#   artifact/package/    bin/packages 下的 *.apk
#   artifact/buildinfo/  *.buildinfo / *.manifest / .config / feeds.conf.default
#
# 最后在 artifact/firmware 里重算 sha256sums，条目名就是加过前缀的文件名。
#
# 用法（必须在 openwrt 源码根目录执行）:
#   Firmware_Name=immortalwrt_25.12-bpi-r4 FILE_DATE=_202612231200 bash scripts/organize.sh
#
# 在 GitHub Actions 里：
#   - name: Organize and Rename Files
#     id: organize
#     if: ${{ steps.compile.outputs.status == 'success' && env.UPLOAD_FIRMWARE == 'true' && !cancelled() }}
#     working-directory: ./openwrt
#     run: bash "$GITHUB_WORKSPACE/scripts/organize.sh"
#
set -euo pipefail

FW_NAME="${Firmware_Name:?Firmware_Name 未设置}"
STAMP="${FILE_DATE:-_$(date +%Y%m%d%H%M)}"
case "$STAMP" in
  _*) : ;;
  *) STAMP="_$STAMP" ;;
esac

# KEEP_ALL=1：保留上游全量产物名（含 *mt798* 内存初始化 bl2、profiles.json、*.buildinfo），
# 只加 "<Firmware_Name><FILE_DATE>_" 前缀，跟早期原方案一致。
KEEP_ALL="${KEEP_ALL:-0}"
if [ "$KEEP_ALL" = "1" ]; then
  # firmware 里要丢掉的零碎产物，可用 DROP_PATTERNS 覆盖（多个用空格分隔）
  DROP_PATTERNS="${DROP_PATTERNS:-}"
else
  DROP_PATTERNS="${DROP_PATTERNS:-*mt798* backports-* .config}"
fi

# COLLECT_R4=1：不再直接 cp，改用 scripts/collect-r4-artifacts.sh 整理成干净文件名，
# 必须同时给出 OUT_PREFIX。这时 firmware 里的文件名已经带前缀，需配 PREFIX_FIRMWARE=0。
COLLECT_R4="${COLLECT_R4:-0}"
PREFIX_FIRMWARE="${PREFIX_FIRMWARE:-1}"
CHECKSUM_NAME="${CHECKSUM_NAME:-sha256sums}"

ROOT="$PWD"
if [ ! -d bin/targets ]; then
  echo "找不到 bin/targets：请在 openwrt 源码根目录执行" >&2
  exit 1
fi

log() { printf '==> %s\n' "$*"; }

log "准备目录"
mkdir -p artifact/firmware artifact/package artifact/buildinfo

log "清理 bin/targets 下的 packages 目录"
find bin/targets -type d -name packages -prune -exec rm -rf {} + 2>/dev/null || true

log "拷贝产物到 artifact/"
if [ "$COLLECT_R4" = "1" ]; then
  : "${OUT_PREFIX:?COLLECT_R4=1 时必须给出 OUT_PREFIX}"
  COLLECT_SCRIPT="${COLLECT_SCRIPT:-${GITHUB_WORKSPACE:+$GITHUB_WORKSPACE/scripts/collect-r4-artifacts.sh}}"
  COLLECT_SCRIPT="${COLLECT_SCRIPT:-../scripts/collect-r4-artifacts.sh}"
  [ -f "$COLLECT_SCRIPT" ] || { echo "找不到 $COLLECT_SCRIPT" >&2; exit 1; }
  MAKE_RAW_IMG="${MAKE_RAW_IMG:-0}" OUT_PREFIX="$OUT_PREFIX" \
    bash "$COLLECT_SCRIPT" ./bin/targets/mediatek/filogic ./artifact/firmware
else
  find bin/targets -type f -exec cp -f {} artifact/firmware/ \;
fi
if [ -d bin/packages ]; then
  find bin/packages -type f -name '*.apk' -exec cp -f {} artifact/package/ \; || true
fi
find bin/targets -type f \( -name '*.buildinfo' -o -name '*.manifest' \) \
  -exec cp -f {} artifact/buildinfo/ \;

cp -f ./.config "artifact/buildinfo/${FW_NAME}.info"
cp -f ./.config "artifact/firmware/${FW_NAME}.info"
if [ -f ./feeds.conf.default ]; then
  cp -f ./feeds.conf.default artifact/buildinfo/
fi

# 关键顺序：先清理再改名。
# 原 workflow 是先 add_prefix 再 rm *.buildinfo / sha256sums，改名后这些 glob
# 一条都匹配不上（已经变成 <name>_<date>_xxx.buildinfo），等于没清。
log "清理 firmware 目录里的多余文件"
cd artifact/firmware
rm -rf packages
rm -f ./*.config ./sha256sums ./SHA256SUMS ./*-sha256sums
# 上游那份 <image_prefix>-sha256sums 是改名前生成的，条目名不带前缀，留着会误导，直接丢掉
if [ "$KEEP_ALL" != "1" ]; then
  rm -f ./*.buildinfo ./*.json
else
  # ram 启动用的 BL2 变体：BPI-R4 是 MT7988 + comb（DDR3/DDR4 自适应），
  # 其余 mt7981/7986/7987 以及 7988 的 ddr3/ddr4 单版本都是给别的板子的，删掉
  for f in ./*-ram-*-bl2.bin; do
    [ -f "$f" ] || continue
    case "$f" in
      *-mt7988-ram-comb-bl2.bin) : ;;
      *) log "丢弃非本机 ram-bl2: ${f#./}"; rm -f "$f" ;;
    esac
  done
fi
for pat in $DROP_PATTERNS; do
  rm -f ./$pat
done
cd "$ROOT"

prefix_dir() {
  local dir="$1" f base
  for f in "$dir"/*; do
    [ -f "$f" ] || continue
    base=${f##*/}
    case "$base" in
      sha256sums|SHA256SUMS) continue ;;        # 校验文件最后生成，不参与改名
    esac
    case "$base" in
      "${FW_NAME}${STAMP}_"*) continue ;;       # 幂等：已经加过前缀就跳过
    esac
    mv -n "$f" "$dir/${FW_NAME}${STAMP}_${base}" 2>/dev/null || true
  done
}

if [ "$PREFIX_FIRMWARE" = "1" ]; then
  log "加前缀：firmware"
  prefix_dir artifact/firmware
else
  log "跳过 firmware 加前缀（文件名由 collect-r4-artifacts.sh 的 OUT_PREFIX 决定）"
fi
log "加前缀：package"
prefix_dir artifact/package
log "加前缀：buildinfo"
prefix_dir artifact/buildinfo

log "重算校验文件 $CHECKSUM_NAME"
cd artifact/firmware
rm -f sha256sums SHA256SUMS
find . -maxdepth 1 -type f ! -name sha256sums ! -name SHA256SUMS -printf '%f\n' \
  | LC_ALL=C sort \
  | while IFS= read -r f; do
      sha256sum "$f" | awk '{ h = $1; $1 = ""; sub(/^ +/, ""); printf "%s *%s\n", h, $0 }'
    done > "$CHECKSUM_NAME"
FW_COUNT=$(grep -c . "$CHECKSUM_NAME" 2>/dev/null || echo 0)
printf '    %s 共 %s 条\n' "$CHECKSUM_NAME" "$FW_COUNT"
FW_ABS="$PWD"
cd "$ROOT"

# GitHub Actions：本地跑时这两个变量不存在，跳过
if [ -n "${GITHUB_ENV:-}" ] && [ -w "${GITHUB_ENV}" ]; then
  printf 'FIRMWARE=%s\n' "$FW_ABS" >> "$GITHUB_ENV"
fi
if [ -n "${GITHUB_OUTPUT:-}" ] && [ -w "${GITHUB_OUTPUT}" ]; then
  printf 'status=success\n' >> "$GITHUB_OUTPUT"
fi

log "完成"
printf 'FIRMWARE=%s\n' "$FW_ABS"
ls -1 "$FW_ABS"
