package require -exact qsys 16.1

set_module_property NAME feeder_cpu_test
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "Digit classifier accelerator"
set_module_property GROUP "Digital System Design"
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true
set_module_property EDITABLE false
set_module_property OPAQUE_ADDRESS_MAP true

# Keep model source with the IP. The callback emits its ROM files into each
# generated fileset, alongside the generated HDL.
set feeder_model_header [file join [get_module_property MODULE_DIRECTORY] model digit_model.h]
foreach fs {synth sim} kind {QUARTUS_SYNTH SIM_VERILOG} {
    add_fileset $fs $kind generate_accelerator_files
    set_fileset_property $fs TOP_LEVEL feeder_cpu_test
}

add_interface clock clock end
add_interface_port clock clk clk Input 1
add_interface reset reset end
set_interface_property reset associatedClock clock
set_interface_property reset synchronousEdges DEASSERT
add_interface_port reset reset reset Input 1

add_interface s0 avalon end
set_interface_property s0 associatedClock clock
set_interface_property s0 associatedReset reset
set_interface_property s0 addressUnits WORDS
set_interface_property s0 bitsPerSymbol 8
set_interface_property s0 readLatency 0
set_interface_property s0 readWaitTime 0
set_interface_property s0 writeWaitTime 0
set_interface_property s0 maximumPendingReadTransactions 0
set_interface_property s0 timingUnits Cycles
add_interface_port s0 avs_address address Input 6
add_interface_port s0 avs_read read Input 1
add_interface_port s0 avs_write write Input 1
add_interface_port s0 avs_writedata writedata Input 32
add_interface_port s0 avs_byteenable byteenable Input 4
add_interface_port s0 avs_readdata readdata Output 32
add_interface_port s0 avs_waitrequest waitrequest Output 1

add_interface debug conduit end
set_interface_property debug associatedClock clock
set_interface_property debug associatedReset reset
foreach {port role width} {
    mon_valid mac_valid 1
    mon_tag mac_tag 8
    mon_pixels pixels 512
    mon_weights weights 512
    mon_sw_result sw_result 32
    mon_bus_read bus_read 1
    mon_bus_write bus_write 1
    mon_bus_address bus_address 6
    mon_bus_writedata bus_writedata 32
    mon_bus_readdata bus_readdata 32
    mon_bus_byteenable bus_byteenable 4
} {
    add_interface_port debug $port $role Output $width
}

proc read_model_array {source name count minimum maximum} {
    set pattern [format {%s\s*\[\s*%d\s*\]\s*=\s*\{([^\}]*)\}} $name $count]
    if {![regexp $pattern $source match body]} {
        error "Cannot find $name\[$count\] in model/digit_model.h"
    }
    # Accept the explicit decimal integer initializers written by train_export.py.
    # Reject expressions, comments and hex literals instead of misreading them.
    set values {}
    foreach token [split $body ,] {
        set token [string trim $token]
        if {$token eq ""} {continue}
        if {![regexp {^-?(0|[1-9][0-9]*)$} $token]} {
            error "Unsupported initializer in $name: $token"
        }
        if {$token < $minimum || $token > $maximum} {
            error "Value outside supported range in $name: $token"
        }
        lappend values $token
    }
    if {[llength $values] != $count} {error "Wrong element count in $name"}
    return $values
}

proc generate_accelerator_files {entity_name} {
    global feeder_model_header
    foreach name {
        input_buffer.sv weight_rom_slice.sv weight_rom_64.sv
        mac_operand_feeder.sv mac_feeder_mmio.sv Mult_stage.sv
        adder_tree.sv mac_line.sv bias_act.sv argmax_unit.sv
        post_mac.sv feeder_cpu_test.sv
    } {
        add_fileset_file $name SYSTEM_VERILOG PATH rtl/$name
    }

    set handle [open $feeder_model_header r]
    set source [read $handle]
    close $handle
    foreach {name expected} {
        DIGIT_PIXELS 64 DIGIT_HIDDEN 64 DIGIT_CLASSES 10 DIGIT_HIDDEN_SHIFT 6
    } {
        set pattern [format {#define\s+%s\s+([0-9]+)} $name]
        if {![regexp $pattern $source match value] || $value != $expected} {
            error "This accelerator requires $name = $expected"
        }
    }
    set w1 [read_model_array $source digit_w1 4096 -128 127]
    set w2 [read_model_array $source digit_w2 640 -128 127]
    # Leave enough signed 32-bit headroom for any supported dot product and round.
    set b1 [read_model_array $source digit_b1 64 -2145394688 2145410975]
    set b2 [read_model_array $source digit_b2 10 -2145394688 2145410975]
    set weights [concat $w1 $w2]
    for {set slice 0} {$slice < 16} {incr slice} {
        set contents ""
        for {set row 0} {$row < 74} {incr row} {
            set word 0
            for {set lane 0} {$lane < 4} {incr lane} {
                set index [expr {$row * 64 + $slice * 4 + $lane}]
                set byte [expr {[lindex $weights $index] & 255}]
                set word [expr {$word | ($byte << (8 * $lane))}]
            }
            append contents [format "%08x\n" [expr {$word & 0xffffffff}]]
        }
        add_fileset_file feeder_rom_w_${slice}.hex HEX TEXT $contents
    }
    set contents ""
    foreach bias [concat $b1 $b2] {
        append contents [format "%08x\n" [expr {$bias & 0xffffffff}]]
    }
    for {set address 74} {$address < 128} {incr address} {
        append contents "00000000\n"
    }
    add_fileset_file feeder_bias.hex HEX TEXT $contents
    send_message INFO "Generated 4736 weights and 74 biases from model/digit_model.h"
}
