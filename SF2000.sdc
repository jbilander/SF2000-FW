# ---------------------------------------------------------------------------
# SF2000.sdc -- timing constraints, Rev. 3A MAX 10, milestone 2
#
# Written fresh for Quartus. Do NOT reuse SF2000-FW.sdc from the Trion branch:
# both are Synopsys SDC, but that file's create_clock targets name Efinity's
# PLL and ports, so here it would either error or -- worse -- constrain nothing
# and let the Timing Analyzer report that everything passes.
#
# Remember this file is not found automatically: Quartus looks for
# <revision>.sdc, which is main_top.sdc. It has to be listed explicitly under
# Assignments -> Settings -> Timing Analyzer.
# ---------------------------------------------------------------------------

# ---- Reference clock -------------------------------------------------------
# C7M is U17's reconstructed 7 MHz arriving on K12 through R2.
#
#   PAL    7.09379 MHz -> 140.968 ns
#   NTSC   7.15909 MHz -> 139.683 ns
#
# One bitstream serves both: the PLL multiplies whatever it is given, so the
# whole design runs 0.9 % faster on NTSC. Constrain at the NTSC period, which
# is the shorter of the two and therefore the one that has to close.
#
# The port is C7M_3V3, the KiCad net name. The clock is *named* C7M because
# that is what it is; only the -to target has to match the port.
#
# Set the ALTPLL wizard's inclk0 frequency to 7.15909 MHz as well. If the two
# disagree you get "PLL cross checking found inconsistent PLL clock settings"
# on every pass, which is noise that hides real warnings.
create_clock -name C7M -period 139.683 [get_ports {C7M_3V3}]

# Everything downstream comes from the PLL, so let the tool work the output
# clocks out rather than naming them here -- the names the wizard gives them
# are its business, not ours.
derive_pll_clocks
derive_clock_uncertainty

# ---- SDRAM clock -----------------------------------------------------------
# main_top drives CLK_SDRAM (P4) straight from the PLL's c0, which carries a
# +202.5 degree phase shift (rtl/pll85.v has the derivation). Model it as a
# generated clock on the port so the I/O delays below have something to be
# relative to.
#
# NO -invert HERE. Until the phase shift landed, main_top drove this pin as
# ~clk_sys and this constraint carried -invert to match. Both moved together.
# If one ever changes without the other the report stays green while the
# hardware is half a period out, so treat them as a pair.
#
# The shift itself needs no mention below: it is already baked into c0 by
# derive_pll_clocks, and this generated clock inherits it from its source.
#
# The source is the PLL's c0 output pin. The path through the megafunction
# changes between Quartus versions, so match it with a wildcard and FAIL LOUDLY
# rather than silently constraining nothing -- which is the failure mode that
# makes a report look green.
set pll_c0 [get_pins -compatibility_mode {u_clk|u_pll|*|*|*|clk[0]}]

if {[get_collection_size $pll_c0] == 1} {
    create_generated_clock -name CLK_SDRAM_out \
        -source $pll_c0 [get_ports {CLK_SDRAM}]
    set sdram_constrained 1
} else {
    post_message -type critical_warning \
        "SF2000.sdc: PLL c0 pin matched [get_collection_size $pll_c0] nodes, expected 1."
    post_message -type critical_warning \
        "SF2000.sdc: SDRAM I/O timing is NOT CONSTRAINED. Fix the wildcard before trusting any SDRAM timing result."
    set sdram_constrained 0
}

# ---- SDRAM I/O timing ------------------------------------------------------
# Alliance Memory AS4C16M16SA-6, all four read off the AC timing table.
#
# tAC IS PER CAS LATENCY, and getting that wrong costs a nanosecond in the
# optimistic direction. The key-specification table near the front quotes
# "tAC3 = 5.0 ns" for the -6, where the 3 is the CAS latency, not a revision.
# This controller runs CL2, and at CL2 the -6 is 6.0 ns -- the slower number,
# not the faster one. Table 16 gives both:
#
#        CL=2    CL=3
#   -6   6.0     5.0
#   -7   6.0     5.4
#
# If CAS_LAT in sdram_ctrl.v ever changes, change this with it.
# IS42S16800J-5 at CL=3. WAS 6.0, which is the Alliance AS4C16M16SA-6 figure
# AT CL=2 -- tAC is per CAS latency, and both the part and the latency changed.
# The ISSI -5 is 4.8 ns at CL3 (5.4 at -6/-7), so this is 1.2 ns of free margin
# on every read path relative to the 12x build, and getting it wrong would
# flatter or penalise every read result in the report.
set sd_tAC 4.8  ;# clock to output valid, MAX, AT CL=3
set sd_tOH 2.5  ;# output data hold, MIN
set sd_tSU 1.5  ;# address/command/data setup, MIN  (tIS)
set sd_tH  0.8  ;# address/command/data hold, MIN   (tIH)

if {$sdram_constrained} {

    # Everything the FPGA drives at the memory. DQ appears in both directions.
    set sdram_out [get_ports { A0_SDRAM  A1_SDRAM  A2_SDRAM  A3_SDRAM
                               A4_SDRAM  A5_SDRAM  A6_SDRAM  A7_SDRAM
                               A8_SDRAM  A9_SDRAM  A10_SDRAM A11_SDRAM
                               A12_SDRAM BA0_SDRAM BA1_SDRAM
                               CS_SDRAM  RAS_SDRAM CAS_SDRAM WE_SDRAM
                               CKE_SDRAM LDQM_SDRAM UDQM_SDRAM
                               DQ0  DQ1  DQ2  DQ3  DQ4  DQ5  DQ6  DQ7
                               DQ8  DQ9  DQ10 DQ11 DQ12 DQ13 DQ14 DQ15 }]

    set sdram_dq  [get_ports { DQ0  DQ1  DQ2  DQ3  DQ4  DQ5  DQ6  DQ7
                               DQ8  DQ9  DQ10 DQ11 DQ12 DQ13 DQ14 DQ15 }]

    # FPGA -> memory: the part needs setup before, and hold after, its own
    # rising edge.
    set_output_delay -clock CLK_SDRAM_out -max  $sd_tSU     $sdram_out
    set_output_delay -clock CLK_SDRAM_out -min [expr {-$sd_tH}] $sdram_out

    # Memory -> FPGA: data appears tAC after the memory's edge at the latest
    # and holds until tOH at the earliest.
    set_input_delay  -clock CLK_SDRAM_out -max  $sd_tAC $sdram_dq
    set_input_delay  -clock CLK_SDRAM_out -min  $sd_tOH $sdram_dq

    # The clock pin itself is the reference, not a datapath.
    # -----------------------------------------------------------------
    # MULTICYCLE PATHS -- required at 24x, harmless at 12x.
    #
    # Both SDRAM I/O paths span more than one clk_sys period once the period
    # is 5.820 ns, and without saying so the Timing Analyzer checks them
    # against the nearest edge and reports failures that are not real.
    #
    # READ, -setup 3. The round trip is clock-to-pin 5.156 + tAC + pad-to-
    # register 1.708 = 12.9 ns, i.e. 2.21 periods, so the capture is three
    # edges away. Measured -8.638 without this; +3.002 with it.
    #
    # WRITE, -setup 2. c0 sits at 450 deg, which derive_pll_clocks normalises
    # to 90 deg because a repeating clock carries no "which period" marker.
    # Quartus then picks the capture edge 1.455 ns after launch, when the one
    # that physically samples the command is 7.275 ns after it. The data needs
    # 5.428 ns to reach the pin, so it is the second edge that matters, not the
    # first. Measured -4.828 without this; +0.992 with it.
    #
    # The -hold values are (setup - 1), which is what keeps a latency shift
    # from inventing a hold violation. Hold was already positive everywhere
    # (0.343 / 0.306 / 0.144) and must stay that way -- check it after adding
    # these, because a wrong hold multiplier here fails in hardware and not in
    # the report.
    #
    # THESE MUST AGREE WITH THE FSM. sdram_ctrl's RD_PIPE parameter is the
    # same fact expressed in the controller: the read data is not back for
    # about 5.5 periods. Change one and you must change the other.
    # -----------------------------------------------------------------
    set_multicycle_path -setup 3 -from $sdram_dq -to [get_registers {sdram_ctrl:u_sdram|rdata[*]}]
    set_multicycle_path -hold  2 -from $sdram_dq -to [get_registers {sdram_ctrl:u_sdram|rdata[*]}]
    set_multicycle_path -setup 2 -to $sdram_out
    set_multicycle_path -hold  1 -to $sdram_out

    set_false_path -to [get_ports {CLK_SDRAM}]
}

# ---- Static outputs --------------------------------------------------------
# The bus isolation controls are constants in this milestone. They become real
# timed signals when the bus logic arrives; until then they have no path worth
# analysing, and leaving them unconstrained produces noise in the report that
# hides anything that matters.
set_false_path -to [get_ports {OE_ABUS}]
set_false_path -to [get_ports {OE_D_HIGH}]
set_false_path -to [get_ports {OE_D_LOW}]
set_false_path -to [get_ports {DATA_DIR}]
set_false_path -to [get_ports {CP_BUF_OE}]
set_false_path -to [get_ports {CP_D_DIR}]
set_false_path -to [get_ports {CP_RESET}]

# An LED. It does not have a timing requirement.
set_false_path -to [get_ports {SD_CS}]

# ---- CLKCPU ----------------------------------------------------------------
# CLKCPU is a PLL output going straight to a pin and on to the 68SEC000. In
# this milestone nothing is timed against it, because no bus cycles run, so it
# is left unconstrained on purpose rather than constrained wrongly.
#
# When the bus logic lands this needs doing properly: a create_generated_clock
# on the port, sourced from the PLL output pin, and then set_output_delay on
# everything the CPU samples. Add that with the first cycle-generating commit,
# not before -- a guessed constraint is worse than none, because it reports
# green.
set_false_path -to [get_ports {CLKCPU}]

# ---------------------------------------------------------------------------
# BIST SCAFFOLDING ONLY -- DELETE THIS BLOCK WITH sdram_bist.v
#
# rdata is captured on clk[3] (240 deg) and compared against the expected
# pattern in the BIST on clk[2]. The default relationship between those two is
# 1.940 ns, which is not enough for a 16-bit compare:
#     rdata[3]  -> sdram_bist:u_bist|failed   -2.038
#     rdata[12] -> sdram_bist:u_bist|failed   -1.829
#
# Two cycles is PHYSICALLY TRUE, not a fudge: rdata holds its captured value
# from the S_RD_DONE edge through S_ACK_WAIT until the next read's capture,
# which is many cycles away. The BIST comparator has all of that time.
#
# This constrains the test harness, not the design. When sdram_bist.v goes,
# these two lines go with it -- nothing in the real datapath needs them.
if {$sdram_constrained} {
    set bist_fail [get_registers {sdram_bist:u_bist|failed}]
    if {[get_collection_size $bist_fail] > 0} {
        set_multicycle_path -setup 2 \
            -from [get_registers {sdram_ctrl:u_sdram|rdata[*]}] -to $bist_fail
        set_multicycle_path -hold  1 \
            -from [get_registers {sdram_ctrl:u_sdram|rdata[*]}] -to $bist_fail
    }
}
