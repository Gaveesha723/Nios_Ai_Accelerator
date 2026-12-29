# ============================================================================
# add_accel_to_qsys.tcl - add the digit accelerator to niosv_system.qsys
# ----------------------------------------------------------------------------
# Run ONCE from the project folder in a Nios V / Quartus command shell:
#
#   qsys-script --search-path="$,." --script=scripts/add_accel_to_qsys.tcl
#
# What it does (same as doing it by hand in Platform Designer):
#   * adds instance nios_ai_accel_0 (component nios_ai_accel_hw.tcl), P = 64
#   * clock  <- clk_0.clk
#   * reset  <- clk_0.clk_reset
#   * s0     <- intel_niosv_g_0.data_manager at base 0x8000_1000
#     (inside the CPU's uncached peripheral region A, 0x8000_0000-0x800F_FFFF,
#      next to the JTAG UART at 0x8000_0000)
#   * saves niosv_system.qsys
# Running it again does nothing if nios_ai_accel_0 already exists.
#
# To try another lane count later, change P here (or in the Platform
# Designer parameter editor), then regenerate and recompile.
# ============================================================================
package require -exact qsys 16.1

set lanes 64

load_system niosv_system.qsys

if {[lsearch -exact [get_instances] nios_ai_accel_0] >= 0} {
    puts "nios_ai_accel_0 is already in niosv_system.qsys - nothing to do."
} else {
    add_instance nios_ai_accel_0 nios_ai_accel 1.0
    set_instance_parameter_value nios_ai_accel_0 P $lanes
    set_instance_parameter_value nios_ai_accel_0 PIPE_EVERY 1

    add_connection clk_0.clk       nios_ai_accel_0.clock
    add_connection clk_0.clk_reset nios_ai_accel_0.reset

    add_connection intel_niosv_g_0.data_manager nios_ai_accel_0.s0
    set_connection_parameter_value intel_niosv_g_0.data_manager/nios_ai_accel_0.s0 arbitrationPriority 1
    set_connection_parameter_value intel_niosv_g_0.data_manager/nios_ai_accel_0.s0 baseAddress 0x80001000
    set_connection_parameter_value intel_niosv_g_0.data_manager/nios_ai_accel_0.s0 defaultConnection 0

    save_system niosv_system.qsys
    puts "Added nios_ai_accel_0 (P = $lanes) at 0x80001000 and saved niosv_system.qsys."
}
