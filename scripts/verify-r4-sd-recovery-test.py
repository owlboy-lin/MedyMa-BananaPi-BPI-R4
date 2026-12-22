#!/usr/bin/env python3
"""Check the recovery boot chain in the BPI-R4 SD release artifact (tolerant test build).

这是 scripts/verify-r4-sd-recovery.py 的测试版本，原脚本保持不变。相对原版的差异：

  1. 接受解压后的 *-sdcard.img，也接受压缩的 *-sdcard.img.gz（按扩展名自动判断）。
  2. 不再强制 recovery ramdisk 里存在 lib/upgrade/bpi-r4-sd-recovery ——
     当前仓库没有任何步骤生成该 hook，原脚本会因此误报 missing from recovery。
  3. SD U-Boot 的 boot_recovery= 探测改为软检查（默认只告警）。
  4. sdcard 里没有 recovery 分区时不报错（布局摘除内嵌 recovery 的情况下），只跳过嵌入比对。
  5. 加 --strict 可把上述软检查恢复成硬失败，等价原脚本的严格语义。

用法:
  verify-r4-sd-recovery-test.py <sdcard.img | sdcard.img.gz> [对应的 initramfs-recovery.itb] [--strict]

依赖: dtc(fdtget/fdtoverlay)、u-boot-tools(dumpimage)、python3
"""

import gzip
import hashlib
import lzma
import stat
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

STRICT = "--strict" in sys.argv
WARNINGS = []


def require(condition, message):
    """硬检查失败：与上游脚本一致，直接退出。"""
    if not condition:
        sys.exit(f"SD recovery check failed: {message}")


def soft(condition, message):
    """软检查失败：默认只告警，--strict 时等同于 require。"""
    if condition:
        return
    if STRICT:
        sys.exit(f"SD recovery check failed: {message}")
    WARNINGS.append(message)
    print(f"WARN: {message}", file=sys.stderr)


def open_image(path):
    """同时支持 .img 与 .img.gz。"""
    if path.name.endswith(".gz"):
        return gzip.open(path, "rb")
    return open(path, "rb")


def read_partitions(sd):
    sd.seek(512)
    header = bytearray(sd.read(512))
    require(header[:8] == b"EFI PART", "missing primary GPT")
    size, checksum = struct.unpack_from("<II", header, 12)
    header[16:20] = bytes(4)
    require(92 <= size <= 512 and zlib.crc32(header[:size]) == checksum, "GPT header CRC")
    table_lba, count, stride, checksum = struct.unpack_from("<QIII", header, 72)
    require(0 < count <= 4096 and 128 <= stride <= 512, "invalid GPT entry dimensions")
    sd.seek(table_lba * 512)
    table = sd.read(count * stride)
    require(len(table) == count * stride and zlib.crc32(table) == checksum, "GPT entries CRC")
    parts = {}
    for pos in range(0, len(table), stride):
        if not any(table[pos:pos + 16]):
            continue
        name = table[pos + 56:pos + 128].decode("utf-16-le").rstrip("\0")
        first, last = struct.unpack_from("<QQ", table, pos + 32)
        require(name not in parts and first <= last, f"invalid GPT entry {name}")
        parts[name] = (first * 512, (last + 1) * 512)
    return parts


def verify_sd(card, fit):
    mib = 1024 * 1024
    with open_image(card) as sd:
        parts = read_partitions(sd)
        require(parts.get("production", (0,))[0] == 64 * mib, "unexpected production offset")
        start, end = parts["fip"]
        sd.seek(start)
        env = sd.read(end - start).split(b"\0")
        soft(any(line.startswith(b"boot_recovery=") and
                 b"sdmmc_read_recovery && bootm $loadaddr#$bootconf#$bootconf_sd " in line
                 for line in env),
             "SD U-Boot 环境里没有 boot_recovery=... 的 SD overlay 引导项（上游/自定义 U-Boot 环境可能不同）")
        sd.seek(parts["production"][0])
        require(sd.read(4) == b"\xd0\x0d\xfe\xed", "production FIT magic")

        rec = parts.get("recovery")
        if rec is None:
            soft(False, "sdcard 未内嵌 recovery 分区（布局里已摘除），跳过 recovery 区与嵌入比对")
            return
        require(rec == (12 * mib, 44 * mib), "unexpected recovery partition")
        # GPT 里的 recovery 分区由设备定义固定生成，摘掉内嵌步骤后分区仍在、只是内容为空。
        # 因此必须看分区首字节，而不能只看分区是否存在。
        sd.seek(rec[0])
        if sd.read(4) != b"\xd0\x0d\xfe\xed":
            soft(False, "sdcard 的 recovery 分区未写入 FIT（本线未内嵌 recovery），跳过嵌入比对")
            return
        size = fit.stat().st_size
        require(0 < size <= 32 * mib, "recovery FIT does not fit")
        sd.seek(rec[0])
        embedded = sd.read(size)
        require(embedded == fit.read_bytes(), "embedded recovery differs from the published FIT")
        # mmc_read_vol reads 0x100 sectors before imszb walks the FIT tree.
        require(len(embedded) >= 40 and embedded[:4] == b"\xd0\x0d\xfe\xed", "recovery FIT header")
        tree_size = struct.unpack_from(">I", embedded, 4)[0]
        require(40 <= tree_size <= min(size, 0x100 * 512),
                "recovery FIT tree exceeds U-Boot's initial SD read")


def check_cpio(blob):
    directories = {"etc", "lib", "proc", "sbin", "sys", "tmp", "usr"}
    programs = {"init", "bin/sh", "bin/busybox", "sbin/init", "sbin/procd",
                "sbin/sysupgrade", "usr/sbin/fitblk"}
    required = directories | programs | {"dev/console", "dev/null",
                                         "lib/upgrade/fit.sh", "lib/upgrade/platform.sh"}
    optional = {"lib/upgrade/bpi-r4-sd-recovery"}
    entries = {}
    pos = 0
    while True:
        require(blob[pos:pos + 6] == b"070701", "invalid newc archive")
        fields = [int(blob[i:i + 8], 16) for i in range(pos + 6, pos + 110, 8)]
        mode, size, major, minor, namesize = (fields[i] for i in (1, 6, 9, 10, 11))
        pos += 110
        require(0 < namesize <= len(blob) - pos and blob[pos + namesize - 1] == 0, "invalid cpio name")
        name = blob[pos:pos + namesize - 1].decode().removeprefix("./")
        pos = (pos + namesize + 3) & ~3
        require(pos + size <= len(blob), "truncated cpio payload")
        if name == "TRAILER!!!":
            break
        if name in required or name in optional:
            entries[name] = (mode, major, minor)
        pos = (pos + size + 3) & ~3
    require(required <= entries.keys(), f"missing from recovery: {sorted(required - entries.keys())}")
    soft(optional <= entries.keys(),
         "recovery 里没有 lib/upgrade/bpi-r4-sd-recovery（本仓库未生成该 hook，属预期）")
    for name, device in (("dev/console", (5, 1)), ("dev/null", (1, 3))):
        mode, major, minor = entries[name]
        require(stat.S_ISCHR(mode) and (major, minor) == device, name)
    for name in directories:
        mode = entries[name][0]
        require(stat.S_ISDIR(mode) and mode & 0o001, f"{name} is not traversable")
    for name in programs:
        require(entries[name][0] & 0o111, f"{name} is not executable")


def decompress_ramdisk(blob):
    """按 magic 自适应解压 initrd：gzip / xz / lzma / zstd / 裸 cpio。

    lean 线是 XZ，全功能线是 uncompressed，不同 DTS/构建选项下还会出现
    zstd 或 .lzma，硬编码 gzip 会在全功能线的 175MB FIT 上直接抛
    BadGzipFile。
    """
    if blob[:6] == b"070701" or blob[:6] == b"070702":
        return blob
    if blob[:2] == b"\x1f\x8b":
        return gzip.decompress(blob)
    if blob[:6] == b"\xfd7zXZ\x00":
        return lzma.decompress(blob)
    if blob[:3] == b"\x5d\x00\x00":
        return lzma.decompress(blob, format=lzma.FORMAT_ALONE)
    if blob[:4] == b"\x28\xb5\x2f\xfd":
        try:
            from compression import zstd  # Python 3.14+
            return zstd.decompress(blob)
        except ImportError:
            out = subprocess.run(["zstd", "-dc"], input=blob, check=True,
                                 stdout=subprocess.PIPE).stdout
            return out
    require(False, f"unknown ramdisk compression, magic {blob[:6]!r}")
    return None


def fdt(*args):
    return subprocess.check_output(["fdtget", *args], text=True).strip()


def verify_fit(fit, work):
    board = "mt7988a-bananapi-bpi-r4"
    config = f"/configurations/config-{board}"
    images = fdt("-l", fit, "/images").splitlines()
    for prop, node, kind in (("kernel", config, "kernel"), ("ramdisk", config, "ramdisk"),
                              ("fdt", config, "flat_dt"), ("fdt", f"/configurations/{board}-sd", "flat_dt")):
        image = fdt(fit, node, prop)
        require(fdt(fit, "/images/" + image, "type") == kind, f"wrong {prop} type")
        require(fdt(fit, "/images/" + image, "arch") == "arm64", f"wrong {prop} architecture")
        dest = work / (prop if node == config else "sd.dtbo")
        subprocess.run(["dumpimage", "-T", "flat_dt", "-p", str(images.index(image)),
                        "-o", dest, fit], check=True, stdout=subprocess.DEVNULL)
        data = dest.read_bytes()
        hashes = [n for n in fdt("-l", fit, "/images/" + image).splitlines() if n.startswith("hash")]
        require(hashes, f"missing FIT hash for {image}")
        for name in hashes:
            path = f"/images/{image}/{name}"
            algo = fdt(fit, path, "algo")
            digest = (struct.pack(">I", zlib.crc32(data)) if algo == "crc32"
                      else hashlib.new(algo, data).digest())
            stored = bytes(int(n, 16) for n in fdt("-t", "bx", fit, path, "value").split())
            require(digest == stored, f"{image} {algo} hash")
    combined = work / "combined.dtb"
    subprocess.run(["fdtoverlay", "-i", work / "fdt", "-o", combined, work / "sd.dtbo"], check=True)
    require(int(fdt("-t", "x", combined, "/chosen", "rootdisk-sd"), 16) > 0, "missing SD rootdisk")
    check_cpio(decompress_ramdisk((work / "ramdisk").read_bytes()))


def resolve_fit(card, explicit):
    if explicit:
        return explicit
    for suffix in ("-sdcard.img.gz", "-sdcard.img"):
        if card.name.endswith(suffix):
            return card.with_name(card.name.removesuffix(suffix) + "-initramfs-recovery.itb")
    require(False, f"unexpected image name {card.name}")
    return None


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    require(args, f"usage: {Path(sys.argv[0]).name} <sdcard.img[.gz]> [initramfs-recovery.itb] [--strict]")
    card = Path(args[0])
    require(card.is_file(), f"image not found: {card}")
    fit = resolve_fit(card, Path(args[1]) if len(args) > 1 else None)
    require(fit.is_file(), f"recovery FIT not found: {fit}")
    verify_sd(card, fit)
    with tempfile.TemporaryDirectory() as work:
        verify_fit(fit, Path(work))
    if WARNINGS:
        print(f"{card.name}: 结构性检查通过，但有 {len(WARNINGS)} 条告警（见上，--strict 可升级为失败）")
    else:
        print(f"{card.name}: SD U-Boot, GPT, recovery image, SD overlay and recovery tools verified")


if __name__ == "__main__":
    main()
