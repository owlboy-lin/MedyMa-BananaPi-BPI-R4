#!/usr/bin/env python3
"""校验 emmc-gpt.bin 的分区布局是否能在 BPI-R4 的 8GB eMMC 上落地。

生产的 gpt.bin 由 `ptgen -g ... -p $(CONFIG_TARGET_ROOTFS_PARTSIZE)M@64M` 生成，
PARTSIZE 填大了（比如 8192）会产出一张"盘有 8256MiB"的表：
写到 7456MiB 的 eMMC 上，production 分区直接越过盘尾，overlay 全废。
所以这里在做镜像之后、发布之前拦一道。

用法:
    scripts/check-emmc-gpt.py <gpt.bin> [--expect-partsize 7168]
        [--disk-mib 7456] [--safe-end-mib 7392]

退出码: 0 通过（可能有 warning）；1 不通过。
"""
import argparse
import struct
import sys

ENTRY_SIZE = 128
SECTOR = 512


def read_gpt(path):
    with open(path, "rb") as fh:
        data = fh.read()
    if len(data) < 1024 + ENTRY_SIZE:
        raise SystemExit("文件太小，不是 GPT: %s" % path)
    hdr = data[SECTOR:SECTOR + 92]
    sig = hdr[:8]
    if sig != b"EFI PART":
        raise SystemExit("GPT 签名不对: %r" % sig)
    first_usable, last_usable = struct.unpack("<QQ", hdr[40:56])
    parts = []
    for i in range(128):
        off = 1024 + i * ENTRY_SIZE
        ent = data[off:off + ENTRY_SIZE]
        if len(ent) < ENTRY_SIZE:
            break
        if ent[:16] == b"\x00" * 16:      # 类型 GUID 全零 = 空条目
            continue
        name = ent[56:128].decode("utf-16le", "ignore").rstrip("\x00")
        start, end = struct.unpack("<QQ", ent[32:48])
        if start == 0 and end == 0:
            continue
        parts.append((name.strip() or "(unnamed)", start, end))
    return first_usable, last_usable, parts


def mib(sectors):
    return (sectors + 1) * SECTOR / (1024 * 1024)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("gpt")
    ap.add_argument("--expect-partsize", type=int, default=None,
                    help="期望的 CONFIG_TARGET_ROOTFS_PARTSIZE（MiB）")
    ap.add_argument("--disk-mib", type=float, default=7456.0,
                    help="目标 eMMC 容量（MiB），BPI-R4 板载 8GB 实测 7456")
    ap.add_argument("--safe-end-mib", type=float, default=7392.0,
                    help="production 结束位置上限，给备份 GPT 留余量")
    args = ap.parse_args()

    first_usable, last_usable, parts = read_gpt(args.gpt)
    print("GPT: %s" % args.gpt)
    print("  first_usable=%d  last_usable=%d (表声明的盘尾 %.0f MiB)"
          % (first_usable, last_usable, mib(last_usable)))

    prod = [p for p in parts if p[0] == "production"]
    for name, start, end in parts:
        print("  %-10s %8.1f MiB .. %8.1f MiB  (%6.1f MiB)"
              % (name, start * SECTOR / 2**20, mib(end),
                 (end - start + 1) * SECTOR / 2**20))

    failed = []
    warned = []
    if not prod:
        failed.append("没有 production 分区")
    else:
        _, start, end = prod[0]
        size = (end - start + 1) * SECTOR / 2**20
        end_mib = mib(end)
        if args.expect_partsize is not None and abs(size - args.expect_partsize) > 0.5:
            failed.append("production 实际 %.1f MiB，与 PARTSIZE=%d 不一致"
                          % (size, args.expect_partsize))
        if end_mib > args.disk_mib:
            failed.append("production 结束于 %.0f MiB，超过 eMMC 容量 %.0f MiB"
                          % (end_mib, args.disk_mib))
        elif end_mib > args.safe_end_mib:
            warned.append("production 结束于 %.0f MiB，已贴近盘尾 %.0f MiB，"
                          "备份 GPT 会落在盘外" % (end_mib, args.disk_mib))
        overlay = size - 300  # squashfs+kernel 约占 300MiB，粗估 overlay 上限
        print("  => production %.0f MiB，overlay 约 %.1f GiB"
              % (size, overlay / 1024))
        if overlay < 512:
            warned.append("overlay 估算只有 %.0f MiB，装不了几个插件"
                          % overlay)

    for w in warned:
        print("WARNING: %s" % w)
    for e in failed:
        print("ERROR: %s" % e)
    if failed:
        print("GPT 校验不通过，禁止发布（刷进 eMMC 会废分区表）")
        return 1
    print("GPT 校验通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
