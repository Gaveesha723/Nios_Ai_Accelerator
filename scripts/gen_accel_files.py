#!/usr/bin/env python3
"""
gen_accel_files.py - build the accelerator's model ROM and the testbench's
golden vectors from the SAME model the C code uses (software/app/digit_model.h).

Run from the project root (needs only Python 3, no extra packages):

    python scripts/gen_accel_files.py

Writes:
  MAC Accelerator/model_rom.sv        weight_rom (74 x 512 bit) + bias_rom (128 x 32 bit)
  MAC Accelerator/golden_vectors.svh  inputs + expected z / hidden / digit for tb_nios_ai_accel

Re-run it whenever digit_model.h changes (e.g. after retraining), then
re-generate the Platform Designer system and recompile in Quartus.

ROM layout (what the hardware reads):
  * One ROW = 64 signed int8 weights = 512 bits = one neuron.
      rows  0..63 : Dense 1 neurons  (digit_w1[n*64 + i])
      rows 64..73 : Dense 2 neurons  (digit_w2[k*64 + i])
  * Byte i of a row (bits [8*i +: 8]) is the weight for input i, which
    lines up with x_vec[8*i +: 8] = pixel i (Dense 1) or hidden i (Dense 2).
  * Bias address = {layer, neuron[5:0]}: 0..63 = digit_b1, 64..73 = digit_b2.

The ROMs are written as synchronous case-statement ROMs (Intel's recommended
coding style).  Quartus infers M9K ROM or logic from them, and every
simulator (Questa, Icarus) reads them with no .hex/.mif path to get wrong.
"""
import os
import random
import re
import sys

PIXELS, HIDDEN, CLASSES = 64, 64, 10
HW_SHIFT = 6                     # bias_act_stage SHIFT parameter (fixed in RTL)

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
MODEL_H = os.path.join(ROOT, "software", "app", "digit_model.h")
SAMPLES_H = os.path.join(ROOT, "software", "app", "digit_samples.h")
INPUT_DIR = os.path.join(ROOT, "digit_inputs")
RTL_DIR = os.path.join(ROOT, "MAC Accelerator")


# --------------------------------------------------------------------------
# Parsing
# --------------------------------------------------------------------------
def _c_arrays(text):
    """Return {name: [ints]} for every 'static const <type> name[N] = {...};'."""
    out = {}
    pat = re.compile(r"static\s+const\s+\w+\s+(\w+)\s*\[\s*(\d+)\s*\]\s*=\s*\{(.*?)\};",
                     re.S)
    for name, n, body in pat.findall(text):
        body = re.sub(r"/\*.*?\*/", "", body, flags=re.S)
        vals = [int(v) for v in re.findall(r"-?\d+", body)]
        if len(vals) != int(n):
            raise SystemExit(f"{name}: expected {n} values, found {len(vals)}")
        out[name] = vals
    return out


def load_model():
    text = open(MODEL_H, encoding="utf-8").read()
    defs = dict(re.findall(r"#define\s+(DIGIT_\w+)\s+(-?\d+)", text))
    want = {"DIGIT_PIXELS": PIXELS, "DIGIT_HIDDEN": HIDDEN,
            "DIGIT_CLASSES": CLASSES, "DIGIT_HIDDEN_SHIFT": HW_SHIFT}
    for k, v in want.items():
        if int(defs.get(k, -1)) != v:
            raise SystemExit(f"{k} is {defs.get(k)} in digit_model.h but the RTL "
                             f"is built for {v}. Update the RTL parameters first.")
    a = _c_arrays(text)
    w1, b1, w2, b2 = a["digit_w1"], a["digit_b1"], a["digit_w2"], a["digit_b2"]
    assert len(w1) == HIDDEN * PIXELS and len(w2) == CLASSES * HIDDEN
    assert len(b1) == HIDDEN and len(b2) == CLASSES
    for w in w1 + w2:
        assert -128 <= w <= 127, "weights must be int8"
    for b in b1 + b2:
        assert -(1 << 31) <= b < (1 << 31), "biases must be int32"
    return w1, b1, w2, b2


# --------------------------------------------------------------------------
# Reference model: bit-exact copy of predict_digit() in classifier.c
# --------------------------------------------------------------------------
def activation(acc):
    if acc <= 0:
        return 0
    scaled = (acc + (1 << (HW_SHIFT - 1))) >> HW_SHIFT
    return 255 if scaled > 255 else scaled


def reference(model, pixels):
    w1, b1, w2, b2 = model
    z1 = [b1[n] + sum(pixels[i] * w1[n * PIXELS + i] for i in range(PIXELS))
          for n in range(HIDDEN)]
    hid = [activation(z) for z in z1]
    z2 = [b2[k] + sum(hid[i] * w2[k * HIDDEN + i] for i in range(HIDDEN))
          for k in range(CLASSES)]
    best, best_score = 0, -(1 << 31)
    for k, s in enumerate(z2):          # first maximum wins ('>' in the C code)
        if s > best_score:
            best, best_score = k, s
    return z1, hid, z2, best


# --------------------------------------------------------------------------
# Writers
# --------------------------------------------------------------------------
def hex_row(bytes_signed):
    """Pack 64 int8 values so byte i sits in bits [8*i +: 8]."""
    v = 0
    for i, b in enumerate(bytes_signed):
        v |= (b & 0xFF) << (8 * i)
    return f"{8 * len(bytes_signed)}'h{v:0{2 * len(bytes_signed)}x}"


def write_model_rom(model, path):
    w1, b1, w2, b2 = model
    rows = [w1[n * PIXELS:(n + 1) * PIXELS] for n in range(HIDDEN)] + \
           [w2[k * HIDDEN:(k + 1) * HIDDEN] for k in range(CLASSES)]
    L = []
    L.append("// ============================================================================")
    L.append("// model_rom.sv - GENERATED by scripts/gen_accel_files.py from")
    L.append("//                software/app/digit_model.h.  DO NOT EDIT BY HAND.")
    L.append("// ----------------------------------------------------------------------------")
    L.append("// weight_rom : 74 rows x 512 bits, one neuron per row (rows 0..63 = Dense 1,")
    L.append("//              64..73 = Dense 2).  Byte i of a row = weight for input i.")
    L.append("// bias_rom   : 128 x 32 bits, address {layer, neuron[5:0]}.")
    L.append("// Both ROMs are synchronous: q is valid one clock after addr.")
    L.append("// ============================================================================")
    L.append("")
    L.append("module weight_rom (")
    L.append("    input  logic         clk,")
    L.append("    input  logic [6:0]   addr,")
    L.append("    output logic [511:0] q")
    L.append(");")
    L.append("    always_ff @(posedge clk) begin")
    L.append("        case (addr)")
    for r, row in enumerate(rows):
        layer = "Dense 1" if r < HIDDEN else "Dense 2"
        idx = r if r < HIDDEN else r - HIDDEN
        L.append(f"            // row {r}: {layer} neuron {idx}")
        L.append(f"            7'd{r}: q <= {hex_row(row)};")
    L.append("            default: q <= 512'd0;")
    L.append("        endcase")
    L.append("    end")
    L.append("endmodule")
    L.append("")
    L.append("module bias_rom (")
    L.append("    input  logic        clk,")
    L.append("    input  logic [6:0]  addr,")
    L.append("    output logic [31:0] q")
    L.append(");")
    L.append("    always_ff @(posedge clk) begin")
    L.append("        case (addr)")
    for n, b in enumerate(b1):
        L.append(f"            7'd{n}: q <= 32'h{b & 0xFFFFFFFF:08x};   // b1[{n}] = {b}")
    for k, b in enumerate(b2):
        L.append(f"            7'd{HIDDEN + k}: q <= 32'h{b & 0xFFFFFFFF:08x};   // b2[{k}] = {b}")
    L.append("            default: q <= 32'd0;")
    L.append("        endcase")
    L.append("    end")
    L.append("endmodule")
    open(path, "w", newline="\n").write("\n".join(L) + "\n")


def read_digit_inputs():
    vecs = []
    for d in range(10):
        p = os.path.join(INPUT_DIR, f"{d}.txt")
        if not os.path.exists(p):
            continue
        vals = [int(v) for v in re.findall(r"\d+", open(p).read())]
        if len(vals) != PIXELS:
            raise SystemExit(f"{p}: expected 64 pixels, found {len(vals)}")
        vecs.append((f"digit_inputs/{d}.txt", vals))
    return vecs


def read_samples():
    if not os.path.exists(SAMPLES_H):
        return []
    a = _c_arrays(open(SAMPLES_H, encoding="utf-8").read())
    imgs = a.get("digit_test_images", [])
    return [(f"digit_samples.h image {d}", imgs[d * PIXELS:(d + 1) * PIXELS])
            for d in range(len(imgs) // PIXELS)]


def corner_and_random():
    rng = random.Random(20261211)
    v = [("all zeros", [0] * PIXELS),
         ("all 16 (max classifier input)", [16] * PIXELS),
         ("all 255 (max byte, saturates hidden)", [255] * PIXELS),
         ("checkerboard 0/255", [255 if (i + i // 8) % 2 else 0 for i in range(PIXELS)]),
         ("ramp 4*i", [(4 * i) & 0xFF for i in range(PIXELS)])]
    for k in range(6):
        v.append((f"random 0..16 #{k}", [rng.randint(0, 16) for _ in range(PIXELS)]))
    for k in range(6):
        v.append((f"random 0..255 #{k}", [rng.randint(0, 255) for _ in range(PIXELS)]))
    return v


def write_golden(model, vectors, path):
    n = len(vectors)
    L = []
    L.append("// ============================================================================")
    L.append("// golden_vectors.svh - GENERATED by scripts/gen_accel_files.py.  DO NOT EDIT.")
    L.append("// Expected results from a bit-exact Python copy of predict_digit()")
    L.append("// (classifier.c).  Included inside module tb_nios_ai_accel.")
    L.append("// ============================================================================")
    L.append(f"localparam int GV_N = {n};")
    L.append("logic        [511:0] gv_image [0:GV_N-1];       // byte i = pixel i")
    L.append("logic signed [31:0]  gv_z     [0:GV_N*74-1];    // v*74 + {0..63 Dense1, 64..73 Dense2}")
    L.append("logic        [7:0]   gv_hid   [0:GV_N*64-1];    // v*64 + i")
    L.append("logic        [3:0]   gv_digit [0:GV_N-1];")
    L.append("string               gv_label [0:GV_N-1];")
    L.append("")
    L.append("task automatic gv_load;")
    L.append("begin")
    for v, (label, px) in enumerate(vectors):
        z1, hid, z2, digit = reference(model, px)
        img = 0
        for i, p in enumerate(px):
            img |= (p & 0xFF) << (8 * i)
        L.append(f"    // vector {v}: {label}  ->  expected digit {digit}")
        L.append(f"    gv_image[{v}] = 512'h{img:0128x};")
        L.append(f"    gv_digit[{v}] = 4'd{digit};")
        L.append(f'    gv_label[{v}] = "{label}";')
        for k, z in enumerate(z1 + z2):
            L.append(f"    gv_z[{v * 74 + k}] = {'-' if z < 0 else ''}32'sd{abs(z)};")
        for i, h in enumerate(hid):
            L.append(f"    gv_hid[{v * 64 + i}] = 8'd{h};")
    L.append("end")
    L.append("endtask")
    open(path, "w", newline="\n").write("\n".join(L) + "\n")


def main():
    model = load_model()
    vectors = read_digit_inputs() + read_samples() + corner_and_random()
    write_model_rom(model, os.path.join(RTL_DIR, "model_rom.sv"))
    write_golden(model, vectors, os.path.join(RTL_DIR, "golden_vectors.svh"))
    print("wrote MAC Accelerator/model_rom.sv and MAC Accelerator/golden_vectors.svh")
    print(f"{len(vectors)} golden vectors:")
    for label, px in vectors:
        print(f"  {label:40s} -> digit {reference(model, px)[3]}")


if __name__ == "__main__":
    sys.exit(main())
