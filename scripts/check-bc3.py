#!/usr/bin/env python3
"""Offline GL BC3 check. Python 3.9+, Pillow, git and cc. Pass an unpatched nxnative tree. No iOS build."""
import ctypes as c
import random
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from PIL import Image

patch = Path(__file__).resolve().parents[1] / "engine-patches-next/0601-gl-bc3-a16.patch"
rel = Path("dm/gfx/gl/hle_gl.m")
with tempfile.TemporaryDirectory() as tmp:
    dest = Path(tmp) / rel
    dest.parent.mkdir(parents=True)
    shutil.copyfile(Path(sys.argv[1]) / rel, dest)
    subprocess.run(["git", "apply", str(patch)], cwd=tmp, check=True)
    src = dest.read_text()
    start = src.index("static void ib_bc3_pixels(")
    fn = src[start:src.index("\n}", start)+2].replace("static void", "void", 1)
    lib = Path(tmp) / "decode.so"
    subprocess.run(["cc", "-dynamiclib" if sys.platform == "darwin" else "-shared",
                    "-fPIC", "-x", "c", "-", "-o", str(lib)], check=True,
                   input="#include <stdint.h>\n#include <stddef.h>\n"+fn, text=True)
    decode = c.CDLL(str(lib)).ib_bc3_pixels
    decode.argtypes = [c.c_void_p, c.c_size_t, c.c_uint32, c.c_uint32, c.c_void_p]
    decode.restype = None
    rng = random.Random(15)
    for i in range(1000):
        w, h = rng.randint(1, 64), rng.randint(1, 64)
        row = ((w+3)//4)*16
        pitch = row + (i%5)*16
        rows = [rng.randbytes(row) for _ in range((h+3)//4)]
        expected = Image.frombytes("RGBA", (w,h), b"".join(rows), "bcn", 3).tobytes()
        data = b"".join(r.ljust(pitch, b"X") for r in rows)
        out = c.create_string_buffer(b"!"*(len(expected)+16), len(expected)+16)
        decode(data, pitch, w, h, out)
        if out.raw != expected + b"!"*16:
            raise RuntimeError((i,w,h,pitch))
    print("PASS: patch + 1000 BC3 CPU cases incl. padded rows. Metal not tested.")

