# Loads the Nios V system in Questa with the CPU timer signals visible.
# It does NOT run the simulation and prints no results: you type "run" yourself.
# Based on run_cpu_accelerator.do. Usage, from the sim folder:
#   do run_cpu_view.do accelerator     (CPU with the accelerator)
#   do run_cpu_view.do cpu_only        (same network in software)
onerror {abort}
set source_dir [file normalize [pwd]]
set project_dir [file dirname $source_dir]
set program accelerator
if {[info exists 1] && [set 1] ne ""} {set program [set 1]}
if {$program eq "accelerator"} {
    set build build_accelerator
} elseif {$program eq "cpu_only"} {
    set build build_timed_O2
} else {
    error "Use: do run_cpu_view.do accelerator   or   do run_cpu_view.do cpu_only"
}
set app_hex [file join $project_dir software app $build onchip_memory2_0.hex]
set input_file [file join $source_dir digit_input.txt]
set bsp_header [file join $project_dir software hal_bsp system.h]
set QSYS_SIMDIR [file join $project_dir niosv_system simulation]
set setup_file [file join $QSYS_SIMDIR mentor msim_setup.tcl]
set memory_file [file join $QSYS_SIMDIR submodules niosv_system_onchip_memory2_0.v]
foreach required [list $app_hex $setup_file $memory_file $input_file $bsp_header [file join $source_dir tb_cpu_accelerator.sv] [file join $source_dir uart_rx_from_file.sv]] {
    if {![file isfile $required]} {error "Missing file: $required"}
}
# Same HAL stdin/stdout prerequisites used by run_classifier.do.
set f [open $bsp_header r]
set bsp_text [read $f]
close $f
foreach stream {ALT_STDIN ALT_STDOUT} {
    set pattern [format {(?m)^\s*#define\s+%s\s+"/dev/jtag_uart_0"} $stream]
    if {![regexp $pattern $bsp_text]} {
        error "$stream must be /dev/jtag_uart_0. Update the copied BSP and rebuild."
    }
}
if {[regexp {(?m)^\s*#define\s+ALT_SIM_OPTIMIZE(?:\s|$)} $bsp_text]} {
    error "Set hal.enable_sim_optimize=false in the copied BSP and rebuild for getchar input."
}

proc validate_digit_file {filename} {
    if {![file isfile $filename]} {error "Missing image file: $filename"}
    if {[file size $filename] >= 65535} {error "Image file is too large"}
    set f [open $filename r]
    set text [read $f]
    close $f
    if {[regexp {[^0-9, \t\r\n]} $text]} {
        error "Use only decimal pixels, spaces, commas and newlines; no I prefix, semicolon, label or C syntax."
    }
    set values [regexp -all -inline {[0-9]+} $text]
    if {[llength $values] != 64} {error "Expected exactly 64 pixels; found [llength $values]"}
    foreach value $values {
        set decimal [string trimleft $value 0]
        if {$decimal eq ""} {set decimal 0}
        if {[string length $decimal] > 2 || $decimal > 16} {
            error "Pixel '$value' is outside this model's 0..16 input range"
        }
    }
}
validate_digit_file $input_file

set f [open $memory_file r]
set memory_source [read $f]
close $f
set memory_names {}
foreach {whole name} [regexp -all -inline {\.init_file\s*(?:=|\()\s*"([^"]+)"} $memory_source] {
    if {$name eq "UNUSED"} {error "Enable on-chip RAM initialization and regenerate HDL."}
    lappend memory_names $name
}
if {[llength $memory_names] == 0 &&
    [regexp {\mparameter\s+INIT_FILE\s*=\s*"([^"]+)"} $memory_source whole name]} {
    if {$name eq "UNUSED"} {error "Enable on-chip RAM initialization and regenerate HDL."}
    lappend memory_names $name
}
if {[llength $memory_names] == 0} {
    error "Could not identify the RAM initialization filename. Inspect $memory_file before simulation."
}
catch {quit -sim}
set run_dir [file join $project_dir accelerator_file_uart_work]
file mkdir $run_dir
cd $run_dir
set TOP_LEVEL_NAME tb_cpu_accelerator
set SYSTEM_INSTANCE_NAME ""
set USER_DEFINED_COMPILE_OPTIONS ""
set USER_DEFINED_VERILOG_COMPILE_OPTIONS ""
set USER_DEFINED_VHDL_COMPILE_OPTIONS ""
set USER_DEFINED_ELAB_OPTIONS "-onfinish stop"
source $setup_file
dev_com
com
# Replace ONLY the simulation RX model in its generated simulation library.
# Vendor files stay unchanged. A later normal com restores the vendor model.
vlog -sv -work jtag_uart_0 [file join $source_dir uart_rx_from_file.sv]
vlog -sv -work work [file join $source_dir tb_cpu_accelerator.sv]
# Use the actual build output after the generated setup's memory-copy step.
foreach name [lsort -unique $memory_names] {
    set destination [file normalize [file join $run_dir $name]]
    set prefix [string tolower "[file normalize $project_dir]/"]
    if {[string first $prefix [string tolower $destination]] != 0} {
        error "RAM init path points outside the copied project: $destination. Change it in Platform Designer and regenerate."
    }
    file mkdir [file dirname $destination]
    if {![string equal -nocase $destination $app_hex]} {
        file copy -force $app_hex $destination
    }
}
# The custom fileset callback generated these model files during Generate HDL.
foreach name [concat [glob -nocomplain -directory [file join $QSYS_SIMDIR submodules] feeder_rom_w_*.hex] \
                     [glob -nocomplain -directory [file join $QSYS_SIMDIR submodules] feeder_bias.hex]] {
    file copy -force $name [file tail $name]
}
foreach name {feeder_bias.hex feeder_rom_w_0.hex feeder_rom_w_1.hex feeder_rom_w_2.hex feeder_rom_w_3.hex feeder_rom_w_4.hex feeder_rom_w_5.hex feeder_rom_w_6.hex feeder_rom_w_7.hex feeder_rom_w_8.hex feeder_rom_w_9.hex feeder_rom_w_10.hex feeder_rom_w_11.hex feeder_rom_w_12.hex feeder_rom_w_13.hex feeder_rom_w_14.hex feeder_rom_w_15.hex} {
    if {![file isfile $name]} {error "Missing generated $name. Regenerate the updated component in Platform Designer."}
}
file copy -force $input_file [file join $run_dir digit_input.txt]
set TOP_LEVEL_NAME tb_cpu_accelerator
elab_debug
view wave
add wave sim:/tb_cpu_accelerator/clk
# CPU timer: every timestamp in the C program is three reads close together.
# The MIDDLE read returns the low 32 bits, which count clock cycles.
set timer sim:/tb_cpu_accelerator/dut/mm_interconnect_0_intel_niosv_g_0_timer_sw_agent
add wave -divider {CPU timer}
add wave ${timer}_read
add wave -radix unsigned ${timer}_address
add wave ${timer}_readdatavalid
add wave -radix unsigned ${timer}_readdata
add wave -divider {Accelerator bus}
add wave sim:/tb_cpu_accelerator/bus_write sim:/tb_cpu_accelerator/bus_read
add wave -radix unsigned sim:/tb_cpu_accelerator/bus_address
add wave -radix hexadecimal sim:/tb_cpu_accelerator/bus_writedata sim:/tb_cpu_accelerator/bus_readdata
add wave sim:/tb_cpu_accelerator/mac_valid
add wave sim:/tb_cpu_accelerator/inference_active
add wave -radix unsigned sim:/tb_cpu_accelerator/predicted_digit
puts "READY: loaded $program from $app_hex"
puts "Nothing has run yet. Type: run 1 ms"
