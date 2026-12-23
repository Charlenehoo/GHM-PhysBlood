import glob
import lzma
import os
import re
import struct
import subprocess
import tempfile
import zlib

SRC_DIR = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),"shadersrc")
LZMA_PROPS = b"\x5d\x00\x00\x00\x01"  # lc=3, lp=0, pb=2, dict=16MB

def find_fxc() -> str:
    candidates = [
        r"C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64\fxc.exe",
        r"C:\Program Files (x86)\Windows Kits\10\bin\10.0.22621.0\x64\fxc.exe",
    ]
    for p in candidates:
        if os.path.exists(p):
            return p
    hits = sorted(glob.glob(r"C:\Program Files (x86)\Windows Kits\10\bin\*\x64\fxc.exe"), reverse=True)
    if hits:
        return hits[0]
    raise FileNotFoundError("Could not locate Windows SDK fxc.exe")


def lzma1_encode_no_eos(data: bytes) -> bytes:
    """Exact pure-Python LZMA1 range coder (lc=3, lp=0, pb=2, NO EOS marker)."""
    low = 0
    rng = 0xFFFFFFFF
    cache = 0
    cache_size = 1
    out = bytearray()

    def shift_low():
        nonlocal low, cache, cache_size
        if low < 0xFF000000 or (low >> 32) != 0:
            temp = cache
            carry = low >> 32
            while True:
                out.append((temp + carry) & 0xFF)
                temp = 0xFF
                cache_size -= 1
                if cache_size == 0:
                    break
            cache = (low >> 24) & 0xFF
        cache_size += 1
        low = (low & 0x00FFFFFF) << 8

    def enc_bit(probs, idx, bit):
        nonlocal low, rng
        prob = probs[idx]
        bound = (rng >> 11) * prob
        if bit == 0:
            rng = bound
            probs[idx] = prob + ((2048 - prob) >> 5)
        else:
            low += bound
            rng -= bound
            probs[idx] = prob - (prob >> 5)
        if rng < 0x01000000:
            rng <<= 8
            shift_low()

    is_match = [1024] * 4
    lit_probs = [[1024] * 256 for _ in range(8)]
    prev = 0
    for pos, b in enumerate(data):
        enc_bit(is_match, pos & 3, 0)
        lp = lit_probs[prev >> 5]
        sym = 1
        for i in range(7, -1, -1):
            bit = (b >> i) & 1
            enc_bit(lp, sym, bit)
            sym = (sym << 1) | bit
        prev = b
    for _ in range(5):
        shift_low()
    return bytes(out)


def pack_vcs_v6(dxbc: bytes) -> bytes:
    dyn_payload = struct.pack("<II", 0, len(dxbc)) + dxbc
    enc = lzma1_encode_no_eos(dyn_payload)
    dec = lzma.decompress(LZMA_PROPS + struct.pack("<Q", len(dyn_payload)) + enc, format=lzma.FORMAT_ALONE)
    if dec != dyn_payload:
        raise RuntimeError("LZMA KNOWN_SZ round-trip mismatch!")
    try:
        lzma.decompress(LZMA_PROPS + struct.pack("<Q", 0xFFFFFFFFFFFFFFFF) + enc, format=lzma.FORMAT_ALONE)
        raise RuntimeError("LZMA stream unexpectedly contained an EOS marker!")
    except lzma.LZMAError:
        pass

    lz_block = b"LZMA" + struct.pack("<II", len(dyn_payload), len(enc)) + LZMA_PROPS + enc
    combo_chunk = struct.pack("<I", 0x40000000 | len(lz_block)) + lz_block + struct.pack("<I", 0xFFFFFFFF)
    hdr = struct.pack("<7I", 6, 1, 1, 0, 0, 2, zlib.crc32(dxbc) & 0xFFFFFFFF)
    recs = struct.pack("<IIII", 0, 48, 0xFFFFFFFF, 48 + len(combo_chunk))
    dups = struct.pack("<I", 0)
    return hdr + recs + dups + combo_chunk


def verify_vcs_bytes(data: bytes, expected_dxbc: bytes) -> None:
    ver, total_combos, dyn_combos, flags, centroid, num_static, crc = struct.unpack_from("<7I", data, 0)
    assert ver == 6 and total_combos == 1 and dyn_combos == 1 and num_static == 2
    r0_id, r0_off, r1_id, r1_off = struct.unpack_from("<4I", data, 28)
    dups = struct.unpack_from("<I", data, 44)[0]
    assert r0_id == 0 and r0_off == 48 and r1_id == 0xFFFFFFFF and r1_off == len(data) and dups == 0
    chunk_sz_flags = struct.unpack_from("<I", data, 48)[0]
    assert (chunk_sz_flags & 0x40000000) != 0
    lz_len = chunk_sz_flags & 0x3FFFFFFF
    magic = data[52:56]
    u_sz, c_sz = struct.unpack_from("<II", data, 56)
    props = data[64:69]
    stream = data[69:69 + c_sz]
    tail = struct.unpack_from("<I", data, 69 + c_sz)[0]
    assert magic == b"LZMA" and props == LZMA_PROPS and lz_len == 17 + c_sz and tail == 0xFFFFFFFF
    raw = lzma.decompress(props + struct.pack("<Q", u_sz) + stream, format=lzma.FORMAT_ALONE)
    combo_id, bc_len = struct.unpack_from("<II", raw, 0)
    dxbc = raw[8:]
    assert combo_id == 0 and bc_len == len(dxbc) and dxbc == expected_dxbc
    assert (zlib.crc32(dxbc) & 0xFFFFFFFF) == crc


def compile_one(fxc: str, hlsl_path: str, workdir: str):
    fname = os.path.basename(hlsl_path)
    stem = os.path.splitext(fname)[0]
    profile = "ps_3_0" if stem.endswith("_ps30") else "vs_3_0"

    tmp_bin = os.path.join(workdir, stem + ".bin")
    tmp_asm = os.path.join(workdir, stem + ".asm")
    opt_used = "3"

    def run_fxc(opt):
        for p in (tmp_bin, tmp_asm):
            if os.path.exists(p):
                os.remove(p)
        cmd = [
            fxc, "/nologo", "/T", profile, "/E", "main",
            "/O" + opt, "/I", SRC_DIR, "/I", os.path.join(SRC_DIR, "include"),
            "/Fo", tmp_bin, "/Fc", tmp_asm, hlsl_path,
        ]
        return subprocess.run(cmd, capture_output=True, text=True)

    opt_used = "1" if stem in ("surface_ps30","surfstatic_ps30") else "3"
    r = run_fxc(opt_used)
    combined = (r.stdout + "\n" + r.stderr).strip()
    if (r.returncode != 0 or not os.path.exists(tmp_bin)) and "X4505" in combined:
        opt_used = "1"
        r = run_fxc("1")
        combined = (r.stdout + "\n" + r.stderr).strip()

    if r.returncode != 0 or not os.path.exists(tmp_bin):
        return False, opt_used, -1, -1, None, combined

    dxbc = open(tmp_bin, "rb").read()
    asm = open(tmp_asm, "r", errors="ignore").read()
    m_slots = re.search(r"approximately\s+(\d+)\s+instruction\s+slots", asm)
    slots = int(m_slots.group(1)) if m_slots else 0
    asm_code = "\n".join(line.split("//", 1)[0] for line in asm.splitlines())
    rm = re.findall(r"\br(\d+)\b", asm_code)
    regs = (max(int(x) for x in rm) + 1) if rm else 0
    if regs > 32:
        return False, opt_used, slots, regs, None, f"Register spill: {regs}/32"
    if slots > 4096:
        return False, opt_used, slots, regs, None, f"Instruction slot limit exceeded: {slots}/4096"

    vcs = pack_vcs_v6(dxbc)
    verify_vcs_bytes(vcs, dxbc)
    return True, opt_used, slots, regs, vcs, ""


def main():
    from pathlib import Path
    root = Path(SRC_DIR).parent
    target = root / 'prebuilt/shaders/fxc'
    pre = re.search(r'GHMPB\.ShaderPrefix = "(\w+)"', (root/'addon/ghm_physblood/lua/ghm_physblood/sh_shaderver.lua').read_text(encoding='utf-8'))[1]
    fxc = find_fxc()
    with tempfile.TemporaryDirectory() as work:
        for p in sorted(target.glob(pre+'*.vcs')):
            src = Path(SRC_DIR) / (p.stem[len(pre):]+'.hlsl')
            ok, opt, slots, regs, data, err = compile_one(fxc, str(src), work)
            if not ok or data != p.read_bytes():
                raise SystemExit(f'{p.name} mismatch {err}')
            print(p.name,slots,regs)

if __name__ == '__main__':
    main()
