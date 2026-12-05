#!/usr/bin/env python3
"""
gen_rom.py - build the weight-ROM init files for the MAC accelerator.

ROM layout (what the hardware reads each cycle):
  * One ROW = 64 signed int8 weights = 512 bits = one neuron.
  * rows  0..63 : Dense 1 neurons  (W1[n][0..63])
  * rows 64..73 : Dense 2 neurons  (W2[k][0..63])   -> 74 rows total
  * The 512-bit row is split across 16 ROM slices, each 32 bits wide
    (one M9K block each).  Slice j holds weight bytes 4j..4j+3 of every row,
    little-endian: weight byte 4j sits in bits [7:0], byte 4j+3 in bits [31:24].
    So in Verilog:  w_vec[8*i +: 8] = byte i of the row = slice[i/4][8*(i%4) +: 8]
Outputs: rom_w_0.hex ... rom_w_15.hex  (74 lines of 8 hex digits each)

Usage:
    python3 gen_rom.py W1.npy W2.npy [outdir]       # int8 arrays, shapes (64,64) and (10,64)
    python3 gen_rom.py --selftest
"""
import sys, os
import numpy as np

def build_rows(W1, W2):
    W1 = np.asarray(W1); W2 = np.asarray(W2)
    assert W1.shape == (64, 64) and W2.shape == (10, 64), "expected W1 (64,64), W2 (10,64)"
    assert W1.min() >= -128 and W1.max() <= 127 and W2.min() >= -128 and W2.max() <= 127
    return np.vstack([W1, W2]).astype(np.int8)            # (74, 64)

def write_slices(rows, outdir):
    os.makedirs(outdir, exist_ok=True)
    u = rows.astype(np.int8).view(np.uint8).astype(np.uint32)   # two's complement bytes
    for j in range(16):
        b = u[:, 4*j:4*j+4]
        words = b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16) | (b[:, 3] << 24)
        with open(os.path.join(outdir, f"rom_w_{j}.hex"), "w") as f:
            for w in words:
                f.write(f"{int(w):08x}\n")

def read_back(outdir):
    cols = []
    for j in range(16):
        words = [int(l, 16) for l in open(os.path.join(outdir, f"rom_w_{j}.hex"))]
        cols.append(np.array([[(w >> (8*k)) & 0xFF for k in range(4)] for w in words], dtype=np.uint8))
    return np.hstack(cols).view(np.int8)                          # (74, 64)

if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "--selftest":
        rng = np.random.default_rng(1)
        W1 = rng.integers(-128, 128, (64, 64)); W2 = rng.integers(-128, 128, (10, 64))
        rows = build_rows(W1, W2); write_slices(rows, "rom_test")
        assert np.array_equal(read_back("rom_test"), rows); print("selftest OK")
    else:
        W1 = np.load(sys.argv[1]); W2 = np.load(sys.argv[2])
        out = sys.argv[3] if len(sys.argv) > 3 else "rom_hex"
        write_slices(build_rows(W1, W2), out); print("wrote 16 files to", out)