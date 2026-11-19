# Run with Questa's do command. Place sim_classifier in the project root.
onerror {abort}
# Launch from sim_classifier; [info script] is not reliable under Questa do.
set kit_dir [file normalize [pwd]]
if {![file isfile [file join $kit_dir run_classifier.do]] || ![file isfile [file join $kit_dir digit_input.txt]]} {
    error "First cd to the sim_classifier folder, then run do run_classifier.do."
}
set project_dir [file dirname $kit_dir]
set QSYS_SIMDIR [file join $project_dir niosv_system testbench]
set setup_file [file join $QSYS_SIMDIR mentor msim_setup.tcl]
set app_hex [file join $project_dir software app build_128k onchip_memory2_0.hex]
set bsp_header [file join $project_dir software hal_bsp system.h]
set memory_hdl [file join $QSYS_SIMDIR niosv_system_tb simulation submodules niosv_system_onchip_memory2_0.v]

foreach required [list $setup_file $app_hex $bsp_header $memory_hdl [file join $kit_dir digit_input.txt]] {
    if {![file exists $required]} {error "Missing required file: $required"}
}

set fh [open $bsp_header r]
set bsp_text [read $fh]
close $fh
foreach stream {ALT_STDIN ALT_STDOUT} {
    set pattern [format {(?m)^\s*#define\s+%s\s+"/dev/jtag_uart_0"} $stream]
    if {![regexp $pattern $bsp_text]} {
        error "$stream must be /dev/jtag_uart_0. Set it in the BSP, regenerate and rebuild the application."
    }
}
if {[regexp {(?m)^\s*#define\s+ALT_SIM_OPTIMIZE(?:\s|$)} $bsp_text]} {
    error "Keep hal.enable_sim_optimize=false for UART input testing; regenerate the BSP and rebuild."
}

set fh [open $memory_hdl r]
set memory_text [read $fh]
close $fh
if {[regexp {\.numwords_a\s*=\s*([0-9]+)} $memory_text -> words] &&
    [regexp {\.width_a\s*=\s*([0-9]+)} $memory_text -> width]} {
    set ram_bytes [expr {$words*$width/8}]
    if {$ram_bytes != 131072} {
        error "Simulation RAM is $ram_bytes bytes, expected 131072. Regenerate the testbench from the current Qsys system."
    }
} else {
    puts "NOTE: Could not automatically verify simulated RAM capacity. Confirm 131072 bytes in Platform Designer and regenerate its testbench."
}

# Ensure every literal on-chip RAM init filename resolves inside the run folder.
set init_names {ram.hex niosv_system_onchip_memory2_0.hex}
foreach {whole name} [regexp -all -inline {\.init_file\s*=\s*"([^"]+)"} $memory_text] {
    if {$name eq "UNUSED"} {error "On-chip RAM initialization is disabled in the simulation HDL."}
    if {[file tail $name] ne $name || [regexp {[:\\/]} $name]} {
        error "RAM uses an explicit init-file path '$name'. Use a plain ram.hex filename and regenerate, or ask for a path-specific script."
    }
    lappend init_names $name
}

catch {quit -sim}
set run_dir [file join $kit_dir work]
file mkdir $run_dir
cd $run_dir
set TOP_LEVEL_NAME niosv_system_tb
set SYSTEM_INSTANCE_NAME ""
set USER_DEFINED_COMPILE_OPTIONS ""
set USER_DEFINED_VERILOG_COMPILE_OPTIONS ""
set USER_DEFINED_VHDL_COMPILE_OPTIONS ""
set USER_DEFINED_ELAB_OPTIONS ""

# The generated script automatically calls file_copy at the end.
source $setup_file
dev_com
com

# Override only the compiled simulation stub in our isolated local library.
vlog -sv -work jtag_uart_0 [file join $kit_dir uart_rx_from_file.sv]

# Copy the current application AFTER all generated copying, BEFORE elaboration.
foreach name [lsort -unique $init_names] {
    file copy -force $app_hex [file join $run_dir $name]
}
file copy -force [file join $kit_dir digit_input.txt] [file join $run_dir digit_input.txt]
elab_debug
run 10 ms
puts "Initial 9 ms completed. Look for the prediction in the Transcript."
puts "If the program is still running, use: run 1 ms"
puts "To test a changed matrix, first enter: cd {$kit_dir}"
puts "Then enter: do run_classifier.do"
