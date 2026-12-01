"""List the GPU architectures a CUDA shared library carries code for.

For checks/ollama.nix (ollama-gpu-library-has-native-sass). A CUDA library
embeds its kernels in the ELF section .nv_fatbin as a run of fatbin
containers, and each container holds one entry per target: SASS (kind 2, a
cubin the GPU runs as-is) or PTX (kind 1, virtual-ISA source the DRIVER must
JIT-compile, at run time, before the first launch of each kernel). This walks
those containers with nothing but the standard library, so the guard needs no
unfree NVIDIA tooling in the sandbox.

The layout, as read here: a container header {u32 magic 0xBA55ED50, u16
version, u16 header size, u64 body size}; each entry {u16 kind, u16 version,
u32 header size, u64 padded payload size, ..., u32 sm arch at offset 28}.

Cross-checked on 2026-11-30 against NVIDIA's own cuobjdump 13.5.37
(`--list-elf` / `--list-ptx`) over both libggml-cuda.so files of Ollama
0.33.2: the same architecture sets, 142 containers each. cuobjdump spells the
arch-specific variants sm_90a / sm_120a; this parser reports their bare
number, so for those it counts both sm_90 and sm_90a under 90.

Usage: python3 cuda-fatbin-archs.py LIB
Prints `containers N`, `sass A B ...` and `ptx A B ...` (bare numbers, e.g.
86). Exit 2 if LIB has no .nv_fatbin or no container in it parses -- a parse
that finds nothing must never read as "no SASS", or as anything else.
"""
import struct
import sys

MAGIC = 0xBA55ED50
KIND_PTX, KIND_SASS = 1, 2


def section(path, name):
    with open(path, "rb") as f:
        ident = f.read(64)
        if ident[:4] != b"\x7fELF" or ident[4] != 2:
            return None
        (shoff,) = struct.unpack_from("<Q", ident, 0x28)
        shentsize, shnum, shstrndx = struct.unpack_from("<HHH", ident, 0x3A)
        f.seek(shoff)
        raw = f.read(shentsize * shnum)
        hdrs = [struct.unpack_from("<IIQQQQ", raw, i * shentsize) for i in range(shnum)]
        f.seek(hdrs[shstrndx][4])
        names = f.read(hdrs[shstrndx][5])
        for h in hdrs:
            if names[h[0]:names.index(b"\0", h[0])].decode() == name:
                f.seek(h[4])
                return f.read(h[5])
    return None


def main(path):
    data = section(path, ".nv_fatbin")
    if not data:
        print(f"{path}: no .nv_fatbin section")
        return 2
    sass, ptx, containers, off = set(), set(), 0, 0
    while off + 16 <= len(data):
        magic, _ver, hsize, size = struct.unpack_from("<IHHQ", data, off)
        if magic != MAGIC:
            off += 8  # containers are 8-byte aligned
            continue
        containers += 1
        p, end = off + hsize, off + hsize + size
        while p + 32 <= end:
            kind, _ever, ehsize, psize = struct.unpack_from("<HHIQ", data, p)
            (arch,) = struct.unpack_from("<I", data, p + 28)
            if kind == KIND_SASS:
                sass.add(arch)
            elif kind == KIND_PTX:
                ptx.add(arch)
            if ehsize + psize == 0:
                break
            p += ehsize + psize
        off = end
    if containers == 0 or not (sass or ptx):
        print(f"{path}: .nv_fatbin present but no fatbin container parsed")
        return 2
    print("containers", containers)
    print("sass", *sorted(sass))
    print("ptx", *sorted(ptx))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
