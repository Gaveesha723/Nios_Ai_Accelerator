onerror {abort}
# Questa's do interpreter may leave [info script] empty. Launch from the
# sim_classifier folder and capture its absolute path BEFORE changing directory.
set kit_dir [file normalize [pwd]]
if {![file isfile [file join $kit_dir check_rx.do]] || ![file isfile [file join $kit_dir digit_input.txt]]} {
    error "First cd to the sim_classifier folder containing check_rx.do and digit_input.txt, then run do check_rx.do."
}
catch {quit -sim}
file mkdir [file join $kit_dir rx_check_work]
cd [file join $kit_dir rx_check_work]
file copy -force [file join $kit_dir digit_input.txt] ./digit_input.txt
if {![file isdirectory rx_check_lib]} {vlib rx_check_lib}
vmap rx_check_lib ./rx_check_lib
vlog -sv -work rx_check_lib [file join $kit_dir uart_rx_from_file.sv] [file join $kit_dir uart_rx_file_selftest.sv]
vsim -t ps -onfinish stop rx_check_lib.uart_rx_file_selftest
run -all
