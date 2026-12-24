# ---------------------------------------------------------------------------
# timing_paths.tcl -- dump the failing setup paths.
#
# v2. The first version filtered with -from_clock AND -to_clock on the 85 MHz
# clock, which reports only register-to-register paths INSIDE that domain.
# Those all pass. The paths that actually fail cross between clocks -- SDRAM
# read data is launched by CLK_SDRAM_out and latched by clk[0] -- so the filter
# excluded exactly the thing being looked for and the report came back clean
# while the compile log said -3.186.
#
# Lesson kept in the file: report the unfiltered worst paths FIRST, and only
# then narrow down.
#
# Run from the project directory:
#
#     quartus_sta -t timing_paths.tcl
# ---------------------------------------------------------------------------

project_open SF2000 -revision main_top

create_timing_netlist -model slow
read_sdc SF2000.sdc
update_timing_netlist

set clk85 {u_clk|u_pll|altpll_component|auto_generated|pll1|clk[0]}

# ---- 1. the real worst paths, no filtering at all -------------------------
puts "\n---- worst 40 setup paths in the whole design ----"
report_timing -setup -npaths 40 -detail summary \
    -file timing_worst.rpt

puts "---- worst 3 of those in full, every cell on the path ----"
report_timing -setup -npaths 3 -detail full_path \
    -file timing_worst_full.rpt

# ---- 2. which clock domains talk to each other, and how much --------------
# Says how the -44 ns of total negative slack is distributed between domains.
puts "---- clock transfers ----"
report_clock_transfers -file timing_transfers.rpt

# ---- 3. the two SDRAM directions, separately ------------------------------
# Reads: launched by the memory's clock, latched by the controller's.
puts "---- SDRAM READ paths (CLK_SDRAM_out -> clk[0]) ----"
report_timing -setup -npaths 25 -detail summary \
    -from_clock CLK_SDRAM_out -to_clock $clk85 \
    -file timing_sdram_read.rpt

# Writes: launched by the controller's clock, latched by the memory's.
puts "---- SDRAM WRITE paths (clk[0] -> CLK_SDRAM_out) ----"
report_timing -setup -npaths 25 -detail summary \
    -from_clock $clk85 -to_clock CLK_SDRAM_out \
    -file timing_sdram_write.rpt

puts "---- worst READ path in full ----"
report_timing -setup -npaths 1 -detail full_path \
    -from_clock CLK_SDRAM_out -to_clock $clk85 \
    -file timing_sdram_read_full.rpt

# ---- 4. the C7M synchroniser, which warning 15055 is about ----------------
# c7m_s[0] samples the 7 MHz pin as DATA while that pin also feeds the PLL.
# Worth seeing on its own whether or not it is the worst path.
puts "---- C7M into the clk_sys domain ----"
report_timing -setup -npaths 5 -detail summary \
    -from_clock C7M -to_clock $clk85 \
    -file timing_c7m_cdc.rpt

delete_timing_netlist
project_close
