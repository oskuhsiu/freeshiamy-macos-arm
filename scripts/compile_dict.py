#!/usr/bin/env python3
"""Compile FreeShiamy text tables into a compact lossless binary dictionary (FSDB v1)."""

import lzma
import struct
import sys
from collections import defaultdict
from pathlib import Path

MAGIC = b"FSDB"
SUFFIXES = "vrsfwlcb"
TONE_KEYS = set("6347")


def parse_cin(text: str):
    if text.startswith("\ufeff"):
        text = text[1:]
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    has_sections = any(line.lower().split() == ["%chardef", "begin"] for line in lines)
    in_section = not has_sections
    rows = []
    for line in lines:
        marker = line.lower().split()
        if marker == ["%chardef", "begin"]:
            in_section = True
        elif marker == ["%chardef", "end"]:
            in_section = False
        elif in_section and not line.startswith("%") and not line.startswith("# "):
            parts = line.split(None, 1)
            if len(parts) == 2:
                val = parts[1].strip()
                if val:
                    rows.append((parts[0].lower(), val))
    return rows


def parse_phonetics(text: str):
    rows = []
    for reading, raw_val in parse_cin(text):
        val = raw_val.split(" #")[0].strip()
        if len(val) == 1:
            rows.append((reading, val))
    return rows


def parse_simplified(text: str):
    pairs = {}
    for line in text.splitlines():
        parts = line.split(None, 1)
        if len(parts) == 2 and len(parts[0]) == 1:
            targets = parts[1].split()
            if targets:
                src = ord(parts[0])
                tgt = ord(targets[0]) if len(targets[0]) == 1 else None
                if tgt is None:
                    raise ValueError(f"Non-single simplified target: {line!r}")
                pairs[src] = tgt
    return sorted((s, t) for s, t in pairs.items() if s != t)


def encode_uleb(buf: bytearray, value: int):
    assert value >= 0
    while value >= 0x80:
        buf.append((value & 0x7F) | 0x80)
        value >>= 7
    buf.append(value)


def compress_best_xz(data: bytes, candidates=((1, 0, 0), (2, 0, 0), (3, 0, 0), (1, 1, 1))) -> bytes:
    best = None
    for lc, lp, pb in candidates:
        filters = [{
            "id": lzma.FILTER_LZMA2,
            "dict_size": 131072,
            "lc": lc,
            "lp": lp,
            "pb": pb,
            "mode": lzma.MODE_NORMAL,
            "nice_len": 273,
            "mf": lzma.MF_BT4,
        }]
        out = lzma.compress(data, format=lzma.FORMAT_XZ, check=lzma.CHECK_NONE, filters=filters)
        if best is None or len(out) < len(best):
            best = out
    return best


def without_tone(reading: str) -> str:
    if reading and reading[-1] in TONE_KEYS:
        return reading[:-1]
    return reading


def build_fs_block(fs_rows):
    exact = defaultdict(list)
    for code, val in fs_rows:
        if val not in exact[code]:
            exact[code].append(val)

    # Identify pure suffix codes: code = base + suffix[j], exact[code] == [exact[base][j+1]]
    pure_suffix = set()
    for code, vals in exact.items():
        if len(code) > 1 and code[-1] in SUFFIXES and len(vals) == 1:
            j = SUFFIXES.index(code[-1])
            base = exact.get(code[:-1])
            if base is not None and j + 1 < len(base) and base[j + 1] == vals[0]:
                pure_suffix.add(code)

    base_exact = {c: vals for c, vals in exact.items() if c not in pure_suffix}

    # Verify invariants assumed by packed 32-bit representation
    alphabet = sorted(set("".join(exact.keys())))
    assert len(alphabet) <= 31, f"Alphabet too large: {len(alphabet)}"
    assert all(ord(ch) < 128 for ch in alphabet)
    assert all(1 <= len(c) <= 5 for c in base_exact)
    a2i = {ch: i + 1 for i, ch in enumerate(alphabet)}

    # Collect unique single BMP chars and multi-scalar/non-BMP strings
    single_cps = sorted(set(
        ord(v) for vals in base_exact.values() for v in vals
        if len(v) == 1 and (ord(v) < 0xD800 or 0xE000 <= ord(v) <= 0xFFFF)
    ))
    multi_strs = sorted(set(
        v for vals in base_exact.values() for v in vals
        if not (len(v) == 1 and (ord(v) < 0xD800 or 0xE000 <= ord(v) <= 0xFFFF))
    ))
    assert len(multi_strs) <= 2048
    multi_to_u16 = {s: 0xD800 + i for i, s in enumerate(multi_strs)}

    def val_to_u16(v: str) -> int:
        if v in multi_to_u16:
            return multi_to_u16[v]
        return ord(v)

    # Map each value to its base codes
    val_codes = defaultdict(list)
    for code, vals in base_exact.items():
        for v in vals:
            val_codes[val_to_u16(v)].append(code)

    out = bytearray()
    out.append(len(alphabet))
    out.extend("".join(alphabet).encode("ascii"))
    out.extend(struct.pack("<HH", len(single_cps), len(multi_strs)))

    prev = 0
    for cp in single_cps:
        encode_uleb(out, cp - prev)
        prev = cp

    for s in multi_strs:
        b = s.encode("utf-8")
        assert len(b) <= 255
        out.append(len(b))
        out.extend(b)

    # Emit codes for all single chars (in sorted cp order), then all multi_strs (in index order)
    ordered_u16s = list(single_cps) + [0xD800 + i for i in range(len(multi_strs))]
    for u16 in ordered_u16s:
        codes = sorted(val_codes[u16], key=lambda c: (-len(c), c))
        primary = codes[0]
        for ch in primary:
            out.append(a2i[ch])
        for other in codes[1:]:
            out.append(32)
            for idx, ch in enumerate(other):
                if idx == 0 and ch == primary[0]:
                    out.append(33)
                elif idx == len(other) - 1 and ch == primary[-1]:
                    out.append(34)
                else:
                    out.append(a2i[ch])
        out.append(0)

    # Multi-candidate tie-break permutations & suffix mask exceptions in lex order of base codes
    base_lex = sorted(base_exact.keys())
    multi_codes = [c for c in base_lex if len(base_exact[c]) >= 2]

    perm_bytes = bytearray()
    exc_entries = []
    for mi, code in enumerate(multi_codes):
        vals = [val_to_u16(v) for v in base_exact[code]]
        # Decoder starts with vals sorted ascending by u16 value
        rem = sorted(vals)
        for v in vals[:-1]:
            pos = rem.index(v)
            assert pos < 256
            perm_bytes.append(pos)
            rem.pop(pos)

        full_mask = (1 << min(len(vals) - 1, 8)) - 1
        actual_mask = 0
        for j in range(1, min(len(vals), 9)):
            if (code + SUFFIXES[j - 1]) in pure_suffix:
                actual_mask |= (1 << (j - 1))
        if actual_mask != full_mask:
            exc_entries.append((mi, actual_mask))

    out.extend(perm_bytes)
    out.extend(struct.pack("<H", len(exc_entries)))
    prev_mi = 0
    for mi, mask in exc_entries:
        encode_uleb(out, mi - prev_mi)
        prev_mi = mi
        out.append(mask)

    return bytes(out)


def build_sp_block(sp_rows):
    # Split into contiguous reading runs (preserving exact file order, incl. the 4 non-contiguous rows)
    runs = []
    for reading, val in sp_rows:
        cp = ord(val)
        if runs and runs[-1][0] == reading:
            runs[-1][1].append(cp)
        else:
            runs.append((reading, [cp]))

    sp_chars = sorted(set(ord(v) for _, v in sp_rows))
    assert len(sp_chars) < 0x8000
    cp2i = {cp: i for i, cp in enumerate(sp_chars)}

    out = bytearray()
    out.extend(struct.pack("<HH", len(sp_chars), len(runs)))

    prev = 0
    for cp in sp_chars:
        encode_uleb(out, cp - prev)
        prev = cp

    # Front-coded reading names
    prev_r = ""
    for reading, _ in runs:
        lcp = 0
        while lcp < len(prev_r) and lcp < len(reading) and prev_r[lcp] == reading[lcp]:
            lcp += 1
        suf = reading[lcp:].encode("ascii")
        assert lcp < 16 and len(suf) < 16
        out.append((lcp << 4) | len(suf))
        out.extend(suf)
        prev_r = reading

    # Run lengths
    for _, cps in runs:
        encode_uleb(out, len(cps))

    # Run values: 2-byte big-endian; bit 15 = same-syllable back-reference into seen[]
    cur_syl = None
    seen = []
    seen_pos = {}
    for reading, cps in runs:
        syl = without_tone(reading)
        if syl != cur_syl:
            cur_syl = syl
            seen.clear()
            seen_pos.clear()
        for cp in cps:
            if cp in seen_pos and seen_pos[cp] < 0x8000:
                val = 0x8000 | seen_pos[cp]
            else:
                val = cp2i[cp]
                if cp not in seen_pos:
                    seen_pos[cp] = len(seen)
                    seen.append(cp)
            out.append(val >> 8)
            out.append(val & 0xFF)

    return bytes(out)


def build_ts_block(ts_pairs):
    # Compact self-contained palette + index pairs vs direct delta — pick smaller?
    # Keep fixed simple format: palette of unique ts chars (delta) + src_idx delta + tgt_idx (2 bytes BE)
    # Wait: test direct delta vs palette+indices; direct delta is super fast to decode (no extra table!).
    # Let's check direct delta with src_delta + zigzag(tgt - prev_tgt):
    out = bytearray()
    out.extend(struct.pack("<H", len(ts_pairs)))
    prev_s = 0
    for s, _ in ts_pairs:
        encode_uleb(out, s - prev_s)
        prev_s = s
    prev_t = 0
    for _, t in ts_pairs:
        d = t - prev_t
        prev_t = t
        zz = (d << 1) if d >= 0 else ((-d << 1) - 1)
        encode_uleb(out, zz)
    return bytes(out)


def compile_dict(data_dir: Path, output_path: Path):
    fs_rows = parse_cin((data_dir / "freeshiamy.cin").read_text(encoding="utf-8"))
    sp_rows = parse_phonetics((data_dir / "cht_spells.cin").read_text(encoding="utf-8"))
    ts_pairs = parse_simplified((data_dir / "opencc/TSCharacters.txt").read_text(encoding="utf-8"))

    fs_raw = build_fs_block(fs_rows)
    sp_raw = build_sp_block(sp_rows)
    ts_raw = build_ts_block(ts_pairs)

    fs_xz = compress_best_xz(fs_raw)
    sp_xz = compress_best_xz(sp_raw)
    ts_xz = compress_best_xz(ts_raw)

    header = struct.pack(
        "<4sIIIIII",
        MAGIC,
        len(fs_raw), len(fs_xz),
        len(sp_raw), len(sp_xz),
        len(ts_raw), len(ts_xz),
    )
    blob = header + fs_xz + sp_xz + ts_xz
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_bytes(blob)

    print(
        f"Compiled {output_path}: total={len(blob)} B "
        f"(hdr={len(header)}, fs={len(fs_xz)}/{len(fs_raw)}, "
        f"sp={len(sp_xz)}/{len(sp_raw)}, ts={len(ts_xz)}/{len(ts_raw)})"
    )


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <docs/data_dir> <output.fsdb>", file=sys.stderr)
        sys.exit(2)
    compile_dict(Path(sys.argv[1]), Path(sys.argv[2]))
