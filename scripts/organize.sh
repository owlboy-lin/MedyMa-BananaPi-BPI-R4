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

# firmware 里要丢掉的零碎产物，可用 DROP_PATTERNS 覆盖（多个用空格分隔）
DROP_PATTERNS="${DROP_PATTERNS:-*mt798* backports-* .config}"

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
find bin/targets -type f -exec cp -f {} artifact/firmware/ \;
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
rm -f ./*.config ./*.buildinfo ./*.json ./sha256sums ./SHA256SUMS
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

log "加前缀：firmware"
prefix_dir artifact/firmware
log "加前缀：package"
prefix_dir artifact/package
log "加前缀：buildinfo"
prefix_dir artifact/buildinfo

log "重算 sha256sums"
cd artifact/firmware
rm -f sha256sums
find . -maxdepth 1 -type f ! -name sha256sums -printf '%f\n' \
  | LC_ALL=C sort \
  | while IFS= read -r f; do
      sha256sum "$f" | awk '{ h = $1; $1 = ""; sub(/^ +/, ""); printf "%s *%s\n", h, $0 }'
    done > sha256sums
FW_COUNT=$(grep -c . sha256sums 2>/dev/null || echo 0)
printf '    sha256sums 共 %s 条\n' "$FW_COUNT"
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
