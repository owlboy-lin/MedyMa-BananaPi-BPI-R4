#!/usr/bin/env bash
# 把 BPI-R4 的编译产物整理成干净的发布文件名。
#
#   emmc-preloader.bin / emmc-uboot.fip / emmc-gpt.bin  -> eMMC 一套，必须配套使用
#   snand-preloader.bin / snand-uboot.fip                -> SPI-NAND 一套（NAND 无 GPT）
#   sdcard.img                                           -> SD 卡整盘镜像（由 sdcard.img.gz 解压）
#   *-initramfs-recovery.itb / *-squashfs-sysupgrade.itb -> 原样改名
#
# 用法: scripts/collect-r4-artifacts.sh [源目录] [输出目录]
#   MAKE_RAW_IMG=1   额外解压出原始 sdcard.img（默认 0；8GB 级，超过 GitHub Release 单文件 2GB 上限）
#   OUT_PREFIX=xxx   覆盖文件名前缀
#   STRIP_SD_RECOVERY=0  声明"本线必须把 recovery 塞进 SD 的 32MiB 窗口"，
#                        recovery 超限直接失败；未设置或 =1 时只告警（recovery 仅作独立发布）
#   REQUIRE_RECOVERY=0   允许缺少 *-initramfs-recovery.itb（本线未开 INITRAMFS 时用）
set -euo pipefail
export LC_ALL=C

die() { printf >&2 '%s\n' "$*"; exit 1; }

src=${1:-bin/targets/mediatek/filogic}
dest=${2:-$src/release-bpi-r4}
prefix_name=${OUT_PREFIX:-immortalwrt-25.12-bpi-r4}
make_raw_img=${MAKE_RAW_IMG:-0}
strip_sd_recovery=${STRIP_SD_RECOVERY:-1}
require_recovery=${REQUIRE_RECOVERY:-1}

[[ -d $src ]] || die "源目录不存在: $src"

shopt -s nullglob
manifests=("$src"/*.manifest)
[[ ${#manifests[@]} -eq 1 ]] || die "期望 $src 下正好 1 个 .manifest，实际 ${#manifests[@]} 个"
image_prefix=$(basename "${manifests[0]%.manifest}")

mkdir -p "$dest"

copy_artifact() { # $1=源后缀  $2=目标文件名
    local from=$src/$image_prefix-$1
    local to=$dest/$2
    local size
    [[ -f $from ]] || die "缺少产物: $from"
    [[ -s $from ]] || die "产物为空: $from"
    cp -f -- "$from" "$to"
    size=$(stat -c '%s' "$to")
    printf '  %-46s %10s B\n' "$2" "$size"
}

# --- 恢复 / 正式系统镜像 -------------------------------------------------
# REQUIRE_RECOVERY=1（默认）：必须有 *-initramfs-recovery.itb，缺了直接失败
# REQUIRE_RECOVERY=0：本线没开 CONFIG_TARGET_ROOTFS_INITRAMFS，允许缺失并跳过
if [ "$require_recovery" = 0 ]; then
    if [[ -s $src/$image_prefix-initramfs-recovery.itb ]]; then
        copy_artifact initramfs-recovery.itb "$prefix_name-initramfs-recovery.itb"
    else
        printf '  %-46s %10s\n' "$prefix_name-initramfs-recovery.itb" '(未生成，已跳过)'
    fi
else
    copy_artifact initramfs-recovery.itb "$prefix_name-initramfs-recovery.itb"
fi
copy_artifact squashfs-sysupgrade.itb "$prefix_name-squashfs-sysupgrade.itb"

# --- eMMC 一套（preloader + fip + GPT），三者不可拆开混用 -----------------
# 保留 emmc- 前缀，避免与 SPI-NAND 那套混淆
copy_artifact emmc-preloader.bin  "$prefix_name-emmc-preloader.bin"
copy_artifact emmc-bl31-uboot.fip "$prefix_name-emmc-uboot.fip"
copy_artifact emmc-gpt.bin        "$prefix_name-emmc-gpt.bin"

# --- SPI-NAND 一套（U-Boot 从固定偏移读，靠 UBI 布局，无 GPT） ------------
copy_artifact snand-preloader.bin  "$prefix_name-snand-preloader.bin"
copy_artifact snand-bl31-uboot.fip "$prefix_name-snand-uboot.fip"

# --- SD 整盘镜像 ---------------------------------------------------------
sd_gz=$src/$image_prefix-sdcard.img.gz
[[ -f $sd_gz ]] || die "缺少产物: $sd_gz"
if [[ $make_raw_img != 1 ]]; then
    cp -f -- "$sd_gz" "$dest/$prefix_name-sdcard.img.gz"
    printf '  %-46s %10s B\n' "$prefix_name-sdcard.img.gz" "$(stat -c '%s' "$sd_gz")"
else
    raw_size=$(gzip -l "$sd_gz" | awk 'NR==2 {print $2}')
    [[ $raw_size =~ ^[0-9]+$ && $raw_size -gt 0 ]] || die "无法读取 $sd_gz 的解压尺寸"
    free_kb=$(df -Pk "$dest" | awk 'NR==2 {print $4}')
    # 解压需要 raw_size，另外留 1GiB 余量
    need_kb=$(( raw_size / 1024 + 1048576 ))
    if (( free_kb < need_kb )); then
        die "剩余空间不足以解压 SD 镜像（需要约 $(( need_kb / 1024 )) MiB，可用 $(( free_kb / 1024 )) MiB）；可设 MAKE_RAW_IMG=0 只保留 .gz"
    fi
    gunzip -c "$sd_gz" > "$dest/$prefix_name-sdcard.img"
    printf '  %-46s %10s B\n' "$prefix_name-sdcard.img" "$(stat -c '%s' "$dest/$prefix_name-sdcard.img")"
fi

# --- 附带 manifest / 校验和 ----------------------------------------------
cp -f -- "${manifests[0]}" "$dest/$prefix_name.manifest"

# recovery 尺寸判定：
#   STRIP_SD_RECOVERY=0 -> 本线保留 SD 内嵌 recovery，必须 <= 32MiB（12M–44M 窗口），否则硬失败
#   STRIP_SD_RECOVERY=1 -> 本线已摘除内嵌 recovery，itb 只作独立发布，超限仅告警
recovery=$dest/$prefix_name-initramfs-recovery.itb
if [[ ! -f $recovery ]]; then
    printf '  本线未生成 initramfs-recovery.itb（INITRAMFS 未开启），跳过 32MiB 判定\n'
else
    recovery_size=$(stat -c '%s' "$recovery")
    if (( recovery_size > 32 * 1024 * 1024 )); then
        if [ "$strip_sd_recovery" = 0 ]; then
            die "initramfs-recovery.itb 已超过 32MiB（$recovery_size B），SD 恢复分区放不下；继续裁包或改 STRIP_SD_RECOVERY=1"
        fi
        printf '  警告: initramfs-recovery.itb %s B 超过 32MiB，本线未内嵌 recovery，仅作独立发布\n' "$recovery_size"
    else
        printf '  recovery 尺寸 %s B <= 32MiB，可写入 SD 12M–44M 恢复窗口\n' "$recovery_size"
    fi
fi

(cd "$dest" && sha256sum -- * > SHA256SUMS)

printf '\n输出目录: %s\n' "$dest"
printf 'eMMC 写入偏移（来自 sdcard.img 布局）: bl2 @51M / fip @52M / GPT @56M\n'
printf 'SPI-NAND 写入偏移: bl2 @44M / fip @45M\n'
printf 'SD 卡: 直接 dd/Etcher 写 sdcard.img\n'
