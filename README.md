# Hardware Acceleration of a Neural-Network Digit Classifier on Nios V

Team NIOS

A Nios V/g processor with a custom accelerator for an 8x8 digit classifier. The
CPU writes the 64 pixels to the accelerator as 16 words, starts it and reads the
digit back. The accelerator runs the two-layer network with 64 parallel
multipliers. Its weights are in ROMs generated from the model header.

In simulation at 50 MHz, the driver call takes 700 cycles (14 us). The
computation inside the accelerator takes 98 of them.

## Tools

- Quartus Prime Lite 25.1std (device EP4CE115F29C7), with Platform Designer
- Questa Altera FPGA Starter Edition 2025.2
- Ashling RISC-V GCC, CMake and make, installed with Quartus

**The folder path must not contain spaces.** The generated Questa setup script
fails if it does. For example, clone the repo to `C:/Nios_Ai_Accelerator`.

## Folder map

| Path | Contents |
|---|---|
| `Nios_Ai_Accelerator.qpf`, `Nios_Ai_top.*` | Quartus project, settings, timing constraint, top level |
| `niosv_system.qsys` | Platform Designer system |
| `niosv_system/` | Generated HDL for synthesis and simulation |
| `ip/feeder_cpu_test/` | The accelerator: SystemVerilog, model header and component file |
| `software/app/` | C programs: `accelerator_test.c`, and `classifier.c` (CPU only) |
| `software/app/build_*/` | RAM images used by the simulations. Other build output is not in the repo |
| `software/hal_bsp/` | Board support package |
| `sim/` | Testbenches, Questa scripts and the input image `digit_input.txt` |
| `digit_inputs/` | One sample image for each digit, 0 to 9 |
| `ram.hex` | Program loaded into the on-chip RAM (`accelerator_test.c`) |
| `MAC Accelerator/` | Early versions of the MAC pipeline modules. The design uses the ones in `ip/` |
| `sim_classifier/` | Older simulation of the CPU-only program. Generate its testbench in Platform Designer first |

## Simulation in Questa

Start each script from the `sim` folder:

    do run_rtl_accelerator.do     ;# accelerator alone, a few seconds
    do run_cpu_accelerator.do     ;# CPU, software and accelerator, several minutes

To use another image, replace the contents of `sim/digit_input.txt` with a file
from `digit_inputs/`.

## Compile in Quartus

Open `Nios_Ai_Accelerator.qpf` and choose Processing > Start Compilation. After
changing `niosv_system.qsys`, the accelerator RTL or the model header, first
generate the HDL again for synthesis and simulation (Verilog).

## Rebuild the software

In the Nios V Command Shell, from `software/app`:

    cmake -G "Unix Makefiles" -DCMAKE_BUILD_TYPE=Debug -B build_accelerator -S .
    make -C build_accelerator

For Quartus, copy `build_accelerator/onchip_memory2_0.hex` over `ram.hex`.
