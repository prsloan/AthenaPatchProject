#!/usr/bin/env python3
"""Patch Highball FEX xtajit64.dll (a6e116bc) to keep FPCR.AH=1 across ARM64EC exits.

On Apple Silicon with FEAT_AFP, FEX runs translated x86-64 code with FPCR.AH=1
(alternate floating-point behavior for hardware SSE NaN/min/max semantics).
On every ARM64EC exit through ExitFunctionEC (file offset 0x124688, VA
0x180125288), xtajit64.dll previously executed:

    mrs x17, fpcr        ; 0xd53b4411  @ file offset 0x124688
    ...
    bic x17, x17, #2     ; clear FPCR.AH
    msr fpcr, x17        ; serializing pipeline flush (~14-20% of WinMain_Z!)

And on re-entry, FillSpecialRegs (VA 0x1800b3088) already checks
`if (cur_fpcr == target_fpcr) skip` before executing `msr fpcr`.

Replacing the single instruction at file offset 0x124688 with `b +0x1c`
(0x14000007) leaves FPCR.AH=1 across ARM64EC calls so BOTH exit and re-entry
skip the serializing `msr fpcr` while keeping full hardware FEAT_AFP in JIT
code (unlike FEX_HOSTFEATURES=disableafp, which disables hardware AFP).

Usage:
    python3 tools/patch-xtajit64-keepafp.py bin/a6e116bc-xtajit64.dll bin/4c9bf4ce-xtajit64.dll
"""
import hashlib
import struct
import sys

EXPECTED_IN_SHA1_PREFIX = "a6e116bc"
EXPECTED_OUT_SHA1_PREFIX = "4c9bf4ce"
PATCH_OFFSET = 0x124688
OLD_INSN = 0xD53B4411  # mrs x17, fpcr
NEW_INSN = 0x14000007  # b +0x1c


def main() -> int:
    if len(sys.argv) != 3:
        print(f"usage: {sys.argv[0]} <input-a6e116bc-xtajit64.dll> <output-xtajit64.dll>", file=sys.stderr)
        return 2

    in_path, out_path = sys.argv[1], sys.argv[2]
    data = bytearray(open(in_path, "rb").read())

    in_sha1 = hashlib.sha1(data).hexdigest()
    if not in_sha1.startswith(EXPECTED_IN_SHA1_PREFIX):
        print(f"error: input SHA-1 {in_sha1[:8]} != expected {EXPECTED_IN_SHA1_PREFIX}", file=sys.stderr)
        return 1

    (cur,) = struct.unpack_from("<I", data, PATCH_OFFSET)
    if cur != OLD_INSN:
        print(f"error: word at 0x{PATCH_OFFSET:x} is 0x{cur:08x}, expected 0x{OLD_INSN:08x}", file=sys.stderr)
        return 1

    struct.pack_into("<I", data, PATCH_OFFSET, NEW_INSN)
    out_sha1 = hashlib.sha1(data).hexdigest()
    if not out_sha1.startswith(EXPECTED_OUT_SHA1_PREFIX):
        print(f"error: output SHA-1 {out_sha1[:8]} != expected {EXPECTED_OUT_SHA1_PREFIX}", file=sys.stderr)
        return 1

    with open(out_path, "wb") as f:
        f.write(data)
    print(f"patched {in_path} ({in_sha1[:8]}) -> {out_path} ({out_sha1[:8]})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
