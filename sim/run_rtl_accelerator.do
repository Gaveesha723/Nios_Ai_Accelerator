# Optional direct-Avalon test. Run from <copied project>/sim after Generate HDL.
onerror {abort}
set source_dir [file normalize [pwd]]
set project_dir [file dirname $source_dir]
set rtl_dir [file join $project_dir ip feeder_cpu_test rtl]
set model_dir [file join $project_dir niosv_system simulation submodules]
set run_dir [file join $project_dir accelerator_rtl_work]
catch {quit -sim}
file mkdir $run_dir
cd $run_dir
if {![file isdirectory work]} {vlib work}
vmap work work
foreach name {feeder_bias.hex feeder_rom_w_0.hex feeder_rom_w_1.hex feeder_rom_w_2.hex feeder_rom_w_3.hex feeder_rom_w_4.hex feeder_rom_w_5.hex feeder_rom_w_6.hex feeder_rom_w_7.hex feeder_rom_w_8.hex feeder_rom_w_9.hex feeder_rom_w_10.hex feeder_rom_w_11.hex feeder_rom_w_12.hex feeder_rom_w_13.hex feeder_rom_w_14.hex feeder_rom_w_15.hex} {
    file copy -force [file join $model_dir $name] $name
}
vlog -sv -work work {*}[glob -directory $rtl_dir *.sv] [file join $source_dir tb_accelerator.sv]
vsim -onfinish stop -voptargs=+acc work.tb_accelerator
add wave sim:/tb_accelerator/dut/*
run -all
