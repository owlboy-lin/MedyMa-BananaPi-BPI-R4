#!/usr/bin/env bash
# 拆解 BPI-R4 recovery FIT 的体积构成，用来决定下一步裁哪些包。
# 用法: scripts/inspect-r4-initramfs.sh <*-initramfs-recovery.itb>
# 依赖: u-boot-tools(dumpimage), cpio, file
set -euo pipefail
export LC_ALL=C

itb=${1:?用法: $0 <*-initramfs-recovery.itb>}
[[ -f $itb ]] || { echo "找不到 $itb" >&2; exit 1; }

total=$(stat -c '%s' "$itb")
awk -v s="$total" 'BEGIN { printf "FIT 总大小: %.1f MiB (%d B)\n\n", s/1048576, s }'

echo '=== FIT 内部镜像 ==='
dumpimage -l "$itb" | sed -n '1,40p'

idx=$(dumpimage -l "$itb" | awk '
    /Image [0-9]+ \(/ { if (match($0, /Image [0-9]+/)) i = substr($0, RSTART + 6, RLENGTH - 6) }
    /RAMDisk/ { print i; exit }')
if [[ -z ${idx:-} ]]; then
    echo '未找到 RAMDisk 镜像，无法拆解内容（FIT 结构可能已变）' >&2
    exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
dumpimage -T flat_dt -p "$idx" -o "$work/ramdisk" "$itb" >/dev/null

decompress() {
    case $(file -b --mime-type "$1") in
        application/x-gzip | application/gzip) gzip -dc "$1" ;;
        application/x-xz) xz -dc "$1" ;;
        application/x-lzma) lzma -dc "$1" ;;
        application/zstd) zstd -dc "$1" ;;
        application/x-bzip2) bzip2 -dc "$1" ;;
        *) cat "$1" ;;
    esac
}

echo
echo '=== ramdisk 压缩格式 ==='
file -b "$work/ramdisk"

echo
echo '=== 解包后总量 ==='
decompress "$work/ramdisk" | cpio -tv 2>/dev/null |
    awk '{ sum += $5 } END { printf "%.1f MiB 展开后体积（%d 个条目）\n", sum/1048576, NR }'

echo
echo '=== 最大 40 个文件 ==='
decompress "$work/ramdisk" | cpio -tv 2>/dev/null |
    awk '$5 > 0 { printf "%9d  %s\n", $5, $NF }' | sort -rn | head -40

echo
echo '=== 按二级目录汇总（top 25）==='
decompress "$work/ramdisk" | cpio -tv 2>/dev/null | awk '
    {
        p = $NF
        sub(/^\.\//, "", p)
        n = split(p, a, "/")
        key = (n >= 2) ? a[1] "/" a[2] : a[1]
        sum[key] += $5
    }
    END { for (k in sum) printf "%9d  %s\n", sum[k], k }' | sort -rn | head -25
