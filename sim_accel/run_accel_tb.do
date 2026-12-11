# ============================================================================
# run_accel_tb.do - Questa: compile + run the accelerator system testbench
# ----------------------------------------------------------------------------
# In the Questa Transcript:
#     cd {<path to project>/sim_accel}
#     do run_accel_tb.do                 ;# P = 64, with waveforms
#
# Other lane counts (for the speedup-vs-resources sweep):
#     set P 16; do run_accel_tb.do
# Batch mode, no waveforms (Windows cmd or Nios V Command Shell):
#     vsim -c -do "set NOWAVE 1; set P 8; do run_accel_tb.do; quit -f"
#
# Pass criterion: the Transcript ends with "TB PASS".
# The waveform window shows one complete inference: the Avalon writes of the
# image, START, the sequencer issuing 64 + 10 rows, the pipeline valid flags,
# the hidden values, the Dense 2 scores and the final digit.
# ============================================================================
if {![info exists P]}      {set P 64}
if {![info exists NOWAVE]} {set NOWAVE 0}

set kit_dir [file normalize [pwd]]
set rtl_dir [file normalize [file join $kit_dir .. "MAC Accelerator"]]
if {![file exists [file join $rtl_dir golden_vectors.svh]]} {
    error "Cannot find $rtl_dir/golden_vectors.svh. First cd to the sim_accel folder; run 'python scripts/gen_accel_files.py' in the project root if the file is missing."
}

set work_dir [file join $kit_dir work_accel]
file mkdir $work_dir
cd $work_dir
if {[file exists work]} {vdel -lib work -all}
vlib work
vmap work work

set srcs {Mult_stage.sv adder_tree.sv mac_line.sv model_rom.sv bias_act.sv
          hidden_buffer.sv post_mac.sv accel_core.sv nios_ai_accel.sv tb_nios_ai_accel.sv}
set files {}
foreach f $srcs {lappend files [file join $rtl_dir $f]}
vlog -sv -work work "+incdir+$rtl_dir" {*}$files

vsim -voptargs=+acc -gP=$P -gPIPE_EVERY=1 work.tb_nios_ai_accel

if {!$NOWAVE} {
    set tb  /tb_nios_ai_accel
    set top /tb_nios_ai_accel/dut
    set core /tb_nios_ai_accel/dut/u_core
    set post /tb_nios_ai_accel/dut/u_core/u_post
    add wave -noupdate -divider "Avalon bus (CPU side)"
    add wave -noupdate $tb/clk
    add wave -noupdate -radix hex $tb/address
    add wave -noupdate $tb/write
    add wave -noupdate -radix hex $tb/writedata
    add wave -noupdate $tb/read
    add wave -noupdate -radix hex $tb/readdata
    add wave -noupdate -divider "Control"
    add wave -noupdate $top/start
    add wave -noupdate $core/state
    add wave -noupdate -radix unsigned $core/row
    add wave -noupdate -radix unsigned $core/chunk
    add wave -noupdate $core/busy
    add wave -noupdate $core/done
    add wave -noupdate -radix unsigned $top/cycles
    add wave -noupdate -divider "Datapath"
    add wave -noupdate $core/s1_valid
    add wave -noupdate $core/s1_layer
    add wave -noupdate -radix unsigned $core/s1_idx
    add wave -noupdate $core/m_valid
    add wave -noupdate -radix decimal $core/m_sum
    add wave -noupdate $core/a_valid
    add wave -noupdate -radix decimal $core/a_sum
    add wave -noupdate -divider "Bias + activation, buffer, argmax"
    add wave -noupdate $post/a_valid
    add wave -noupdate $post/a_layer
    add wave -noupdate -radix unsigned $post/a_tag
    add wave -noupdate -radix decimal $post/a_z
    add wave -noupdate -radix unsigned $post/a_hid
    add wave -noupdate $post/l1_done
    add wave -noupdate $post/digit_valid
    add wave -noupdate -radix unsigned $post/digit
    configure wave -namecolwidth 260
    configure wave -valuecolwidth 110
}

run -all

if {!$NOWAVE} {
    # zoom on the first inference: START is written about 1 us after reset release
    wave zoom range 0ns 6us
}
cd $kit_dir
