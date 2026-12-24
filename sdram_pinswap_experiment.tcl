# ---------------------------------------------------------------------------
# sdram_pinswap_experiment.tcl -- does the 2.4 ns penalty follow the BALL or
# the SIGNAL?
#
# DO NOT PROGRAM THE RESULTING BITSTREAM. It assigns DQ3 and DQ8 to balls the
# current PCB does not route them to. This is a timing experiment only: it costs
# one recompile and settles a question that would otherwise cost a board spin to
# answer wrongly.
#
# WHY THE EXPERIMENT IS NEEDED
#
# The correlation is strong -- of sixteen DQ balls exactly two carry a VREF
# function and exactly those two fail -- but the mechanism is not proven. The
# packing counts argue against the obvious explanation:
#
#     16 input + 54 output registers packed
#   = 16 rdata + 16 dq_out + 16 dq_oe + 22 address/command
#
# which accounts for all three registers on all sixteen DQ pins, DQ3 and DQ8
# included. If their output registers really are in the pads, "the register
# didn't fit" cannot be the reason their paths are 5.43 ns against 3.03 ns
# everywhere else. Rather than guess again, move them and see.
#
# WHY THESE PARTNERS
#
#   DQ3  U6 (VREFB3N0)  <->  OE_ABUS    U8   two balls away
#   DQ8  R1 (VREFB2N0)  <->  OE_D_HIGH  R6   same column
#
# Both partners are false-pathed constants -- the SDC has set_false_path on
# them and Analysis & Synthesis reports "Pin OE_ABUS is stuck at VCC". They have
# no timing requirement at all, so a 2.4 ns penalty on them costs nothing, and
# they are the only signals near those balls of which that is true. Every SDRAM
# output shares the same CLK_SDRAM_out budget of about +1.9 ns, so none of them
# can absorb 2.4 ns -- swapping DQ8 with UDQM_SDRAM would simply move the
# failure from DQ8 to UDQM.
#
# NOT T6. DTACK_MB_3V3 on T6 is one of the four balls sitting directly on a live
# Amiga bus line through a CBT channel whose /OE is strapped to GND. Its trace
# runs to the backplane, so putting an 85 MHz data line there means a long board
# trace -- and SF2000.sdc carries NO board delay term, so that flight time would
# not appear in any Quartus number while quietly eating real margin.
#
# READING THE RESULT
#
#   DQ3/DQ8 now pass, OE_ABUS/OE_D_HIGH report nothing (false-pathed)
#       -> the penalty follows the ball. The board swap is the fix, and it is
#          worth doing properly in KiCad.
#
#   DQ3/DQ8 still fail on their new balls
#       -> the penalty follows the signal, the VREF story is wrong, and no
#          amount of rerouting helps. Send me the write report and we look
#          again.
#
#     quartus_sh -t sdram_pinswap_experiment.tcl
#     (recompile, run timing_paths.tcl, send timing_sdram_write.rpt)
#
# Afterwards, put the four assignments back by re-running
# sf2000_rev3a_pins.tcl, or swap them back by hand.
# ---------------------------------------------------------------------------

package require ::quartus::project

if {![is_project_open]} { project_open SF2000 -revision main_top }

set_location_assignment PIN_U8 -to DQ3
set_location_assignment PIN_U6 -to OE_ABUS

set_location_assignment PIN_R6 -to DQ8
set_location_assignment PIN_R1 -to OE_D_HIGH

export_assignments
puts ""
puts "swapped for the experiment:"
puts "   DQ3       U6 -> U8      OE_ABUS    U8 -> U6"
puts "   DQ8       R1 -> R6      OE_D_HIGH  R6 -> R1"
puts ""
puts "DO NOT PROGRAM the resulting bitstream -- these balls do not match the PCB."
