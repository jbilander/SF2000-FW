# ---------------------------------------------------------------------------
# sdram_io_registers.tcl -- pack the SDRAM registers into the I/O cells.
#
# Why: the write path fails because the dq_out registers sit in the fabric, two
# nanoseconds of interconnect away from their pins. dq_out[3] -> DQ3 measures
# 6.698 ns of data delay against a 5.820 ns budget, while sdram_a[1] -> A1_SDRAM
# manages 4.699 ns and passes. Moving the register into the pad's own flop takes
# nearly all of that interconnect out of the path.
#
# It is not a tuning tweak, it is required. With the registers in the fabric the
# two directions want incompatible clock phases:
#
#   writes need the SDRAM edge at  >= 7.5 ns after clk[0]
#   reads  need it at              <= 2.6 ns after clk[0]
#
# which has no solution, so no amount of phase shifting fixes this on its own.
# With the registers in the pads both paths shrink to a few hundred picoseconds
# and the window opens to roughly 2.0 .. 6.1 ns, which the current inverted
# clock at 5.820 ns already sits inside.
#
# Run it once:   quartus_sh -t sdram_io_registers.tcl
# then recompile. Check the Fitter report actually honoured it -- a register
# with logic between it and the pin, or an unsupported clock enable, makes
# Quartus decline silently and leave it in the fabric.
# ---------------------------------------------------------------------------

package require ::quartus::project

if {![is_project_open]} { project_open SF2000 -revision main_top }

# ---- outputs: address and command ----
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A0_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A1_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A2_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A3_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A4_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A5_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A6_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A7_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A8_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A9_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A10_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A11_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to A12_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to BA0_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to BA1_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to CS_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to RAS_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to CAS_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to WE_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to CKE_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to LDQM_SDRAM
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to UDQM_SDRAM

# ---- bidirectional: DQ needs all three ----
# output register for write data, output-enable register for the tristate,
# input register for read data.
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ0
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ1
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ2
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ3
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ4
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ5
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ6
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ7
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ8
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ9
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ10
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ11
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ12
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ13
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ14
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to DQ15
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ0
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ1
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ2
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ3
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ4
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ5
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ6
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ7
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ8
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ9
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ10
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ11
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ12
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ13
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ14
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to DQ15
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ0
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ1
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ2
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ3
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ4
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ5
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ6
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ7
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ8
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ9
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ10
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ11
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ12
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ13
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ14
set_instance_assignment -name FAST_INPUT_REGISTER ON -to DQ15

# CLK_SDRAM is driven combinationally from ~clk_sys, so it has no register to
# pack and is deliberately left out.

export_assignments
puts "sdram_io_registers.tcl: assignments written to main_top.qsf"

