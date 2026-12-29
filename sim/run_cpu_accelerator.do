# File-driven JTAG UART input, matching the CPU-only reference method.
# From <copied project>/sim: do run_cpu_accelerator.do
# Optional first argument: path to the built application RAM HEX.
onerror {abort}
set source_dir [file normalize [pwd]]
set project_dir [file dirname $source_dir]
set app_hex [file join $project_dir software app build_accelerator onchip_memory2_0.hex]
if {[info exists 1] && [set 1] ne ""} {set app_hex [file normalize [set 1]]}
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
add wave sim:/tb_cpu_accelerator/clk sim:/tb_cpu_accelerator/rst_n
add wave sim:/tb_cpu_accelerator/bus_write sim:/tb_cpu_accelerator/bus_read
add wave -radix hexadecimal sim:/tb_cpu_accelerator/bus_address sim:/tb_cpu_accelerator/bus_writedata sim:/tb_cpu_accelerator/bus_readdata
add wave sim:/tb_cpu_accelerator/mac_valid
add wave -radix hexadecimal sim:/tb_cpu_accelerator/mac_tag sim:/tb_cpu_accelerator/pixels sim:/tb_cpu_accelerator/weights sim:/tb_cpu_accelerator/sw_result
add wave sim:/tb_cpu_accelerator/cpu_ready sim:/tb_cpu_accelerator/inference_active sim:/tb_cpu_accelerator/test_failed
add wave -radix unsigned sim:/tb_cpu_accelerator/completed_images sim:/tb_cpu_accelerator/predicted_digit

proc prediction_value {name} {
    return [string trim [examine -radix unsigned sim:/tb_cpu_accelerator/$name]]
}
# Questa -onfinish stop returns control after a $fatal. Do not allow the
# polling loop to issue another run and resume an already failed testbench.
proc run_checked {args} {
    run {*}$args
    if {[prediction_value test_failed] eq "1"} {
        error "Simulation stopped at the FIRST monitor failure. Read its diagnostic values above; do not resume this run."
    }
}
proc check_label {expected} {
    if {$expected ne "" && ![regexp {^[0-9]$} $expected]} {
        error "Expected digit must be a single decimal digit 0..9"
    }
}
proc await_prediction {{expected ""}} {
    check_label $expected
    for {set i 0} {$i < 1000} {incr i} {
        run_checked 100 us
        if {[prediction_value rejected_images] ne "0"} {
            error "CPU rejected the image; see the UART output"
        }
        if {[prediction_value completed_images] eq "1"} {
            set digit [prediction_value predicted_digit]
            # Give the HAL UART transmit path time to finish its console output.
            run_checked 1 ms
            puts "IMAGE COMPLETE: predicted digit $digit (CPU loaded pixels and read the accelerator result)."
            if {$expected ne ""} {
                if {$digit == $expected} {
                    puts "CORRECT: prediction matches supplied label $expected."
                } else {
                    puts "INCORRECT: supplied label $expected, predicted $digit."
                }
            }
            return $digit
        }
    }
    error "No prediction within 100 ms simulated time. Check UART/BSP/firmware and the first error."
}

# Re-read a changed file without recompiling firmware or HDL. The supplied RX
# model reads its file in an initial block, so restart the simulation to reload it.
proc predict_file {{filename digit_input.txt} {expected ""}} {
    global source_dir run_dir
    check_label $expected
    if {[file pathtype $filename] eq "relative"} {set filename [file join $source_dir $filename]}
    set filename [file normalize $filename]
    validate_digit_file $filename
    set destination [file normalize [file join $run_dir digit_input.txt]]
    if {![string equal -nocase $filename $destination]} {file copy -force $filename $destination}
    restart -f
    return [await_prediction $expected]
}

await_prediction
puts "Change and save digit_input.txt, then use predict_file to reload it. No build is needed."
puts "Optional labelled check: predict_file {digit_input.txt} 7"
