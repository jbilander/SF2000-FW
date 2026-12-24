# ---------------------------------------------------------------------------
# timing_split.tcl -- which side is the 0.391 ns on?
#
#   quartus_sta -t timing_split.tcl
#
# The compilation log reports ONE worst-case number per clock domain, so
# "+0.391 on CLK_SDRAM_out" could be a read or a write. It matters: the read
# path and the write path move in OPPOSITE directions as the PLL phase changes,
# so knowing which one is binding tells you which way a further nudge would
# have to go -- and whether the DQ3/DQ8 pin swap, which only ever affected
# write paths, would still buy anything.
#
# Writes three files next to the project. Send all three.
# ---------------------------------------------------------------------------

project_open SF2000 -revision main_top
create_timing_netlist -model slow
read_sdc
update_timing_netlist

set dq { DQ0  DQ1  DQ2  DQ3  DQ4  DQ5  DQ6  DQ7
         DQ8  DQ9  DQ10 DQ11 DQ12 DQ13 DQ14 DQ15 }

set cmd { A0_SDRAM  A1_SDRAM  A2_SDRAM  A3_SDRAM  A4_SDRAM  A5_SDRAM
          A6_SDRAM  A7_SDRAM  A8_SDRAM  A9_SDRAM  A10_SDRAM A11_SDRAM
          A12_SDRAM BA0_SDRAM BA1_SDRAM CS_SDRAM  RAS_SDRAM CAS_SDRAM
          WE_SDRAM  CKE_SDRAM LDQM_SDRAM UDQM_SDRAM }

# ---- reads: DQ pad -> capture register --------------------------------------
set f [open timing_split_read.rpt w]
puts $f "READ paths: DQ pad -> capture register. Worst 12, Slow model."
puts $f "These DEGRADE if the phase is increased further."
close $f
report_timing -setup -npaths 12 -detail full_path \
    -from [get_ports $dq] \
    -file timing_split_read.rpt -append

# ---- writes: register -> SDRAM pad ------------------------------------------
set f [open timing_split_write.rpt w]
puts $f "WRITE paths: register -> SDRAM pad (DQ + command/address). Worst 12."
puts $f "These IMPROVE if the phase is increased further."
puts $f "DQ3 (U6) and DQ8 (R1) are the two that refused to pack; watch for them."
close $f
report_timing -setup -npaths 12 -detail full_path \
    -to [get_ports [concat $dq $cmd]] \
    -file timing_split_write.rpt -append

# ---- unfiltered worst, as a cross-check -------------------------------------
# If the worst path here is NOT in either file above, the binding path is
# somewhere I have not been looking, and the read/write framing is wrong.
set f [open timing_split_worst.rpt w]
puts $f "Unfiltered worst 12 setup paths. Cross-check: the worst one should"
puts $f "appear in either the read or the write file. If it does not, the"
puts $f "read/write framing above is missing something."
close $f
report_timing -setup -npaths 12 -detail full_path \
    -file timing_split_worst.rpt -append

delete_timing_netlist
project_close
