# Nios V digit classifier accelerator (Method D)

This branch adds a complete hardware accelerator for the 64 → 64 → 10 digit
classifier, following *Accelerating the Nios V Digit Classifier: Bottlenecks
and Methods* (plan section 4, "build D, with A and B as stepping stones").

The CPU writes the 8×8 image (16 words), writes START, and reads the digit.
Everything else runs in hardware:

* all 4,736 weights and 74 biases stored in on-chip ROM,
* **64 parallel multipliers** (one whole neuron per clock),
* pipelined adder tree, bias, ReLU / round / clamp, hidden buffer and argmax.

One inference takes **100 clocks (2 µs at 50 MHz)** from START to DONE in
simulation. The CPU baseline takes 52,537 clocks.

---

## 1. What changed

| File | Status | What it is |
|---|---|---|
| `MAC Accelerator/Mult_stage.sv` | **fixed** | The 64 parallel uint8 × int8 multipliers. The input registers that the "Bug fix" commit removed are back, so the latency is 2 again, as `mac_line` and `tb_mac_line` expect. That bug failed 250/250 testbench checks. Also maps each lane to a 9×9 DSP multiplier (`multstyle = "dsp"`). |
| `MAC Accelerator/adder_tree.sv` | tidied | Same logic. `always_comb` became `assign` so Icarus can simulate it too. |
| `MAC Accelerator/bias_act.sv` | changed | The bias ROM now comes from the generated `model_rom.sv`, so there is no `bias.hex` path to get wrong. The activation is written with `assign`. Same behaviour. |
| `MAC Accelerator/post_mac.sv` | changed | Removed the `BIAS_FILE` parameter only. |
| `MAC Accelerator/tb_mac_line.sv` | comment only | Corrected file names in the run instructions. |
| `MAC Accelerator/accel_core.sv` | **new** | The layer engine: sequencer FSM, weight ROM read, image/hidden multiplexer, `mac_line`, chunk accumulator (for P < 64), `post_mac`. |
| `MAC Accelerator/nios_ai_accel.sv` | **new** | Avalon-MM slave wrapper and register map. This is the Platform Designer component's top level. |
| `MAC Accelerator/model_rom.sv` | **generated** | Weight ROM (74 × 512 bit) and bias ROM, built from `software/app/digit_model.h`. |
| `MAC Accelerator/golden_vectors.svh` | **generated** | 37 test images with every expected intermediate value. |
| `MAC Accelerator/tb_nios_ai_accel.sv` | **new** | Self-checking system testbench. It drives the bus like the CPU does. |
| `scripts/gen_accel_files.py` | **new** | Generates the two files above. Needs only Python 3. Replaces `Gen rom.py`, which needed `.npy` files that are not in the repo. |
| `nios_ai_accel_hw.tcl` | **new** | Platform Designer component definition (parameter P, clock, reset, slave s0). |
| `scripts/add_accel_to_qsys.tcl` | **new** | Adds the accelerator to `niosv_system.qsys` at 0x8000_1000. |
| `sim_accel/run_accel_tb.do` | **new** | Questa: compiles, runs and shows the waveforms. |
| `software/app/nios_ai_accel.h` | **new** | C driver. |
| `software/app/classifier_accel.c` | **new** | Verifies the accelerator against C, and times baseline, Method A and accelerator over 100 runs each. |
| `software/app/CMakeLists.txt` | changed | Option `DIGIT_ACCEL_APP` (ON by default) picks `classifier_accel.c`. `classifier.c` is unchanged, as the frozen baseline. |

---

## 2. How it works

```
 CPU (Nios V/g) --Avalon--> nios_ai_accel  (0x8000_1000, uncached region)
                               | IMAGE[16 words]  CTRL  STATUS  CYCLES  Z[74]  HIDDEN[64]
                               v
   accel_core:  sequencer --row--> weight_rom (512 bit/row) --+
                    |                                          v
          image ----+--> mux (Dense 1: image, Dense 2: hidden) --> mac_line
                                                          64 multipliers + adder tree
                                                                    |
                hidden_buffer <-- ReLU/round/clamp <-- + bias <-----+
                     |                                    |
                     +--(x for Dense 2)        Dense 2 -> argmax -> digit
```

Pipeline for P = 64: ROM 1 + multipliers 2 + adder tree 6 + bias/activation 3
+ buffer 1 = 13 clocks. Dense 1 issues 64 rows, waits for the last hidden
value, then Dense 2 issues 10 rows: **100 clocks** in total.

**P is a parameter** (2, 4, 8, 16, 32, 64). With P < 64 each neuron takes
64/P clocks and a small accumulator adds the partial sums. These counts were
measured in simulation:

| P | 64 | 32 | 16 | 8 | 4 | 2 |
|---|---|---|---|---|---|---|
| clocks START → DONE | 100 | 174 | 320 | 614 | 1,204 | 2,386 |
| plan's compute estimate (74·64/P) | 74 | 148 | 296 | 592 | 1,184 | 2,368 |

### Register map (byte offsets from 0x8000_1000)

| Offset | Name | Access | Meaning |
|---|---|---|---|
| 0x000–0x03C | IMAGE[0..15] | RW | pixel 4k+j = byte j of IMAGE[k]. Ignored while BUSY. |
| 0x040 | CTRL | W | bit 0 START, bits 15:8 TOKEN |
| 0x044 | STATUS | R | bit 0 BUSY, bit 1 DONE, 15:8 TOKEN of the last finished run, 19:16 DIGIT |
| 0x048 | RESULT | R | digit |
| 0x04C | CYCLES | R | clocks from START to DONE |
| 0x050 | INFO | R | `0x4E41_PP_01` (PP = P) |
| 0x200 + 4n | Z[n] | R | raw sum + bias: n = 0..63 Dense 1, 64..73 Dense 2 scores |
| 0x400 + 4i | HIDDEN[i] | R | hidden value i |

**Why the token.** The CPU's AXI data port may let a STATUS read overtake
the START write. Polling DONE alone could then return the *previous*
image's result. The driver waits until STATUS shows the token it just wrote,
which is safe whatever the bus order.

---

## 3. Step by step (Windows, DE2-115)

**You need:**

* Quartus Prime Lite **25.1std** with Nios V support. Use the same version as
  the rest of the team: `.qsys` files do not move cleanly between versions.
* Questa – Intel FPGA Starter Edition (free licence).
* Python 3.
* The Nios V Command Shell that comes with Quartus.

### Step 1: Simulate first (about 2 minutes)

In the Questa Transcript:

```tcl
cd {C:/Users/user/Documents/GitHub/Nios_Ai_Accelerator/sim_accel}
do run_accel_tb.do
```

The Transcript should end with:

```
PASS vector 36  random 0..255 #5   digit 3 (expected 3)  100 cycles
...
P = 64: 100 clocks per inference (START to DONE), 206 checks, 0 errors
TB PASS
```

The wave window opens zoomed on the first inference. These are the waveforms
to show at the evaluation. For other lane counts:
`set P 16; do run_accel_tb.do`.

The multiplier + adder tree on its own (from `MAC Accelerator`):

```tcl
vlog -sv tb_mac_line.sv mac_line.sv Mult_stage.sv adder_tree.sv
vsim -c tb_mac_line -gP=64 -do "run -all; quit"
```

### Step 2: Add the accelerator to the Nios V system

In the Nios V Command Shell, from the project folder:

```sh
qsys-script --search-path="$,." --script=scripts/add_accel_to_qsys.tcl
```

**Or do it by hand in Platform Designer:**

1. Open `niosv_system.qsys`. In the IP Catalog, go to Project → Accelerators →
   **Nios AI digit accelerator** and add it, with P = 64.
2. Connect `clock` to `clk_0.clk` and `reset` to `clk_0.clk_reset`.
3. Connect `s0` to `intel_niosv_g_0.data_manager`.
4. Set the base address of `s0` to `0x8000_1000` and lock it. The address must
   stay inside 0x8000_0000–0x800F_FFFF, the CPU's uncached peripheral region.

### Step 3: Generate the HDL and compile

1. In Platform Designer, choose Generate → Generate HDL → Synthesis: Verilog.
   From the command line, run
   `qsys-generate niosv_system.qsys --synthesis=VERILOG --search-path="$,."`.
2. In Quartus, run Processing → Start Compilation.
3. Note these figures for the report:
   * **Fitter → Resource Usage Summary:** logic elements, *Embedded
     Multiplier 9-bit elements* (expect about 64 for P = 64), M9K blocks.
   * **Timing Analyzer → Slow 1200 mV 85 °C → Fmax Summary.** All clocks must
     meet 50 MHz.

### Step 4: Program the board

In Tools → Programmer, select `output_files/*.sof` and click Start.

### Step 5: Build and run the software

Regenerating the BSP is optional. The driver falls back to 0x8000_1000 if
`system.h` has no `NIOS_AI_ACCEL_0_BASE`. If you do regenerate it, open
`software/hal_bsp/settings.bsp` in `niosv-bsp-editor`, point it at the new
`niosv_system.sopcinfo`, and click Generate.

In the Nios V Command Shell, from the project folder:

```sh
cmake -S software/app -B software/app/build_accel -G "Unix Makefiles" -DCMAKE_BUILD_TYPE=Release
cmake --build software/app/build_accel
niosv-download -g software/app/build_accel/app.elf
juart-terminal
```

The program self-tests the 10 built-in samples, benchmarks one of them, and
then waits for images. Paste the contents of any `digit_inputs/N.txt`. The
output looks like this (your numbers will differ):

```
Accelerator found at 0x80001000 with P = 64 lanes.
Self-test on 10 built-in samples: PASS (0 failing)
...
  Verification: digit C=3 accel=3 | raw sums 74/74 | hidden 64/64 -> PASS
  Mean of 100 runs each (1 tick = 1 CPU clock at 50000000 Hz):
  CPU baseline (classifier.c loop, -O2)          ~52,500 cycles
  CPU tuned (Method A)                            ...
  Accelerator: write image + START + poll         ...
  Accelerator: START + poll only                  ...
  Accelerator hardware START->DONE (CYCLES)       100 cycles
  Speedup vs CPU baseline                         ...
  Speedup vs CPU tuned (headline)                 ...
```

To build the original CPU-only program instead, add `-DDIGIT_ACCEL_APP=OFF`
to the first cmake command, using a separate build folder.

### Step 6 (optional): P sweep for the report

For each P in 4, 8, 16, 32, 64:

1. Change P (Platform Designer parameter editor).
2. Generate HDL and compile.
3. Note the LEs, the 9-bit multipliers and Fmax.
4. Program the board and run the app.
5. Note the cycles and the speedup.

The plan says a speedup-versus-resources plot is a stronger result than one
design point. It also predicts that the CPU's 16 image writes and the polling
(about 100–250 clocks) become the floor at P = 16–64.

---

## 4. Regenerating after retraining

If `digit_model.h` changes, run this in the project root:

```sh
python scripts/gen_accel_files.py
```

Then re-run the testbench, generate HDL again and recompile. The script
checks that the model is still 64-64-10 with shift 6.

---

## 5. What has been verified, and what has not

Verified while preparing this branch:

* `tb_mac_line`: PASS for P = 2–64 and PIPE_EVERY = 1–3 (18 configurations ×
  250 vectors).
* `tb_nios_ai_accel`: PASS for P = 64, 32, 16, 8, 4, 2. That is 37 images,
  each checked on all 74 raw sums, all 64 hidden values and the digit, plus
  byte enables, writes ignored while busy, START while busy, reset in the
  middle of a run, and back-to-back runs.
* The testbench catches deliberately injected bugs: rounding off by one,
  accumulator not cleared, one wrong weight, writes not locked, token not
  updated.
* The golden values match the C arithmetic exactly on all 37 images, checked
  by compiling the C on a PC.
* Method A gives the same digit as the baseline on 200,000 random images.
* The C compiles cleanly for RV32IM. The inner loop of Method A has no
  register spills: 107 instructions per 32 multiply-adds, against 7
  instructions per term in the baseline.
* Verilator lint finds no driver, latch or width errors.

Simulated with Icarus Verilog and checked with Verilator. **Not yet done:**
the Questa run, the Quartus compile and the board run. Do these on your
machine (steps 1–5).

---

## 6. Troubleshooting

* **Platform Designer cannot find "Nios AI digit accelerator".** Add the
  project folder in Tools → Options → IP Search Path. Or use the
  `--search-path="$,."` option shown above.
* **The app stops at start-up, or prints "no accelerator".** The FPGA holds an
  old `.sof` without `nios_ai_accel_0`. Reprogram it with the new `.sof`.
* **Fitter runs out of memory.** This happened before, on 7 Oct. Close other
  programs, set `NUM_PARALLEL_PROCESSORS` to 1 in the `.qsf`, or compile
  with P = 16 first.
* **The on-chip RAM file path in `niosv_system.qsys`** is still
  `D:/Campus_ACA/.../ram.hex` from another PC. Quartus only warns about it;
  the program is loaded with `niosv-download` anyway.
* **Full-system Questa simulation (`sim_classifier`).** `msim_setup.tcl`
  contains `D:/important/quartus/...`. Regenerate the testbench system on
  your PC first.
