# Classifier input through simulated JTAG UART

## What was found in your supplied files

The generated receive simulation stub assigns `new_rom=0`, `num_bytes=0`,
and `fifo_rdata=0`. Its byte counter resets to zero and never loads any
characters. The receive wrapper's simulation branch does not connect `t_dat`
or `wr_rfifo` to that stub. Forcing the top-level transmit-to-FPGA signals
alone would therefore not supply input to the CPU.

The generated write simulation model already prints characters and instantiates
the UART output logger. The simulation helper in this package replaces only the
compiled receive stub, using its exact module name and port/parameter interface.

The path under test is: ASCII text file -> modeled receive FIFO -> original UART
registers/interrupt logic -> CPU's HAL driver -> getchar -> classifier -> original
UART output model. This is a functional host-input model. It does not simulate
USB-Blaster hardware or serial JTAG scan transactions, and its input timing is
not a measurement of real host transfer performance.

## 1. Extract the folder

Put this folder at:

`D:\Campus_ACA\Sem_5\DSD\Nios_Ai_Accelerator\sim_classifier`

For example, `run_classifier.do` should be directly inside that folder.
Always `cd` to this folder before starting either `.do` script. Each script
captures that absolute directory before switching to its working folder.
This avoids relying on `[info script]`, which can be empty in Questa's `do`
interpreter. If you downloaded the first package, replace both `.do` scripts
with the corrected versions in this package.
The helpers are for Questa only. Do not add their SystemVerilog files to the
Quartus synthesis project or replace the installed/generated vendor source files.

## 2. Refresh the generated testbench

The supplied msim_setup.tcl is stamped October 3 and refers to the older default
memory initialization filename. To ensure the testbench matches the current
hardware, open `niosv_system.qsys` in Platform Designer and confirm:

- On-chip memory: **131072 bytes**, 32-bit data ports.
- Both CPU views of that RAM: **0x00040000–0x0005FFFF**.
- Reset vector: RAM port s1, offset zero.
- System input clock: **50 MHz**.

Use **Generate -> Generate Testbench System**. Generate a **Standard** testbench
(simple clock/reset stimulus), with **Verilog** simulation files, to the existing
`niosv_system/testbench` location. UI wording can vary; the output must contain
`mentor/msim_setup.tcl` and `niosv_system_tb/simulation/niosv_system_tb.v`.
If the dialog differs, share its screenshot before choosing unfamiliar settings.

Hardware parameters should match the current BSP. Regenerating simulation HDL
alone does not require a BSP rebuild. If you change hardware parameters, regenerate
the BSP and rebuild the application first.

## 3. Check the application and BSP

The application must be the interactive classifier which calls `getchar()`.
Its latest memory file must be:

`software/app/build_128k/onchip_memory2_0.hex`

Keep `hal.enable_sim_optimize` **false** for this UART-input test. Both BSP
standard streams must select `/dev/jtag_uart_0`. The runner checks these settings
in `software/hal_bsp/system.h` and stops with instructions if they differ.
If you changed BSP settings, regenerate and rebuild before testing.

## 4. Check the receive helper in Questa

Open Questa Altera FPGA Edition. In its **Transcript**, enter:

```tcl
cd {D:/Campus_ACA/Sem_5/DSD/Nios_Ai_Accelerator/sim_classifier}
do check_rx.do
```

This quick test checks byte order, a full receive buffer, reset replay, and empty
reads. Expect a line beginning `PASS:`. It does not run the CPU yet. If it fails,
send the first error and stop here.

## 5. Run the complete CPU system

The receive test changes the current working directory. Return to the package
folder before running the next script:

```tcl
cd {D:/Campus_ACA/Sem_5/DSD/Nios_Ai_Accelerator/sim_classifier}
do run_classifier.do
```

This script:

1. Creates a separate `sim_classifier/work` simulation directory.
2. Sources your generated setup and compiles its sources.
3. Compiles the custom receive model into `jtag_uart_0` **after** the vendor stub.
4. Copies your current classifier HEX under the required RAM initialization names,
   **after** generated file copying and **before** elaboration.
5. Copies the ASCII matrix into the simulation directory.
6. Elaborates `niosv_system_tb` and initially runs **5 ms** of simulated time.

The script checks RAM capacity when the generated HDL exposes literal width and
depth parameters. Otherwise it reports that automatic checking was unavailable.
An explicit init-file path in the RAM HDL requires an adjusted script; a plain
`ram.hex` filename is supported, as is the old default filename.

## 6. Expected output

You should see:

```text
[UART RX] Loaded ... ASCII bytes from digit_input.txt
```

Then, with the previously supplied classifier/model:

```text
Nios V/g digit classifier: ready for an 8x8 image.
Enter 64 pixels (0..16), separated by commas or spaces:
Predicted digit: 0
```

The supplied matrix is the zero sample you posted. This expected prediction
assumes the same trained weights and classifier as your earlier Colab test.
The program then waits for another image. The message that the CPU-side reader
consumed all bytes means the UART driver drained the modeled FIFO; application
parsing/inference can finish later because the driver may buffer those bytes.

If there are no errors but the CPU needs more simulated time, use:

```tcl
run 5 ms
```

Five milliseconds is an initial observation window, not a predicted inference
time. If output remains absent after another interval, send the Transcript rather
than repeatedly extending the run. If the prompt appears but no bytes are consumed,
we need to inspect the UART IRQ connection/settings and the BSP driver.

The vendor output logger also normally writes
`altera_avalon_jtag_uart_output_stream.dat` in `sim_classifier/work`. Transcript
output is the first place to look; file output can be buffered.

## 7. Change the input

Edit `sim_classifier/digit_input.txt`. It contains **64 numbers**, row-major,
each from **0 to 16**, separated by commas/spaces/newlines. Put only pixel text
in the file: no C declarations, comments, labels, or quotation marks. Save as
ASCII or UTF-8 without BOM. The helper appends a newline if the file has none.

Rerun `run_classifier.do` from the package folder. Each new run or system reset
replays the file from its beginning. You can also put multiple complete matrices
in the file for consecutive predictions. This initial test assumes the existing
64-byte receive FIFO and its normal IRQ threshold; a substantially larger FIFO
may need additional host-pause stimulus to trigger interrupts on a short input.

## Validation scope

The module interface and compile-library ordering were checked against all six
files you supplied. The Tcl flow was checked locally with simulator commands
stubbed out, including execution with an empty `[info script]`, and the example
was checked to contain exactly 64 valid pixels.
Questa and the complete Nios V RTL/software are not available in the assistant's
execution environment. The HDL self-test and full-system run must therefore be
executed in your Questa installation before we can claim simulation success.
