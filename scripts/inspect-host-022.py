#!/usr/bin/env python3
"""Read-only iBuilder 0.2.2 arm64 host preflight. Not a signing or runtime test."""
import argparse
from pathlib import Path
from struct import unpack_from

def inspect(b):
    def u(pos):
        return unpack_from("<I", b, pos)[0]
    if (u(0), u(4), u(12)) != (0xfeedfacf, 0x100000c, 6):
        raise ValueError("expected thin arm64 dylib")
    p, platform, region = 32, None, None
    for _ in range(u(16)):
        kind, length = u(p), u(p+4)
        if length < 8 or p+length > len(b):
            raise ValueError("load command")
        if kind == 0x32:
            platform = u(p+8)
        if kind in (0x80000033, 0x80000022, 0x22):
            off = p + (8 if kind == 0x80000033 else 40)
            region = u(off), u(off+4)
        p += length
    if platform != 2 or not region or sum(region)>len(b):
        raise ValueError("missing iOS device platform or exports")
    data = b[region[0]:sum(region)]
    def leb(pos):
        n = 0
        for shift in range(0, 64, 7):
            v = data[pos]
            pos += 1
            n |= (v & 127) << shift
            if v < 128:
                return n, pos
        raise ValueError("invalid trie integer")
    todo, seen, names = [(0,b"")], set(), set()
    while todo:
        pos, prefix = todo.pop()
        if pos in seen or len(prefix)>4096 or len(seen)>200000:
            raise ValueError("unexpected export trie")
        seen.add(pos)
        size, pos = leb(pos)
        if size and prefix.startswith(b"_"):
            names.add(prefix[1:].decode("ascii", "replace"))
        pos += size
        count = data[pos]
        pos += 1
        for _ in range(count):
            stop = data.index(b"\0",pos)
            child, nxt = leb(stop+1)
            todo.append((child,prefix+data[pos:stop]))
            pos = nxt
    return names

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("host",type=Path)
    args = ap.parse_args()
    root = Path(__file__).resolve().parents[1]
    rows = (root/"contracts/host-surface.tsv").read_text().splitlines()
    contract = {a[0]:a[3] for line in rows if line and not line.startswith("#")
                for a in [line.split("\t")]}
    gate = set(["dm_host_probe_boot","dm_front_set_layer","dm_front_pad_create","dm_front_pad_layout","dm_front_pad_layout_tv","dm_front_tv_attached","dm_game_menu","dm_gamepad_view","dm_glue_start_game","dm_glue_present_game","dm_glue_focus_event","dm_glue_version","dmgame_image_marker","dm_gfx_suspend","dm_audio_suspend","dm_romfs_set_fs_ops","nvn_live_set","nvn_live_ready"])
    if not gate:
        raise ValueError("empty contract gate")
    blob = args.host.read_bytes()
    names = inspect(blob)
    marker = b"1c374d88f11f\0" in blob
    print("arm64 iOS dylib; expected chain string present:",marker)
    print("Requested exports:",len(names & contract.keys()),"/",len(contract))
    print("Required iOS names:",len(names & gate),"/",len(gate))
    print("Missing gate:", sorted(gate-names))
    print("Missing other:",sorted(contract.keys()-names-gate))
    print("Screening only. Verify actual chain, signatures, ABI and Metal separately.")
    raise SystemExit(0 if marker and gate <= names else 1)
