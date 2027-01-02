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
                               BA0_SDRAM BA1_SDRAM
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

    # The BIST's 24-bit address counter, same story.
    #
    # idx increments ONLY in S_GAP, and the machine cannot get back to S_GAP
    # without passing S_LAUNCH and S_ACCESS:
    #
    #     S_GAP (idx <= idx+1) -> S_LAUNCH -> S_ACCESS (waits for ack) -> S_GAP
    #
    # That is three states, so three clocks, and it is three even if ack were
    # to come back combinationally -- the states are sequential regardless.
    # In practice S_ACCESS waits out a row activate plus CL3, so it is far
    # more. Two cycles is therefore conservative, not a fudge.
    #
    # SCOPE MATTERS. This is -from idx -to idx deliberately. idx also feeds
    # addr and pat(idx) -> wdata, and S_LAUNCH reads those on the very next
    # edge: those are true single-cycle paths and must stay that way. Do not
    # widen this to a bare -from.
    #
    # Without this, idx[13] -> idx[*] is the worst path in the whole design at
    # -0.087 ns, 63% of it routing, and no fitter seed closes. It is a 24-bit
    # carry chain being asked to settle in one 5.820 ns period when it has
    # 17.46 ns. Like the lines above, this constrains the test harness, not
    # the design, and goes when sdram_bist.v goes.
    set bist_idx [get_registers {sdram_bist:u_bist|idx[*]}]
    if {[get_collection_size $bist_idx] > 0} {
        set_multicycle_path -setup 2 -from $bist_idx -to $bist_idx
        set_multicycle_path -hold  1 -from $bist_idx -to $bist_idx
    }
}

# ---------------------------------------------------------------------------
# bus_arbiter: everything in it steps on the 7 MHz tick, not on clk_sys.
#
# All three of its always blocks are gated by `tick`, which main_top drives
# from sf2000_clk's c7m_rise. That is a rising-edge detector on the
# synchronised C7M -- (c7m_s[2:1] == 2'b01) -- so it is high for exactly one
# clk_sys cycle in every 24. Every register in the module therefore updates
# at most once per 24 cycles, and a register-to-register path inside it has
# 24 x 5.820 = 139.68 ns, not 5.820.
#
# Four is deliberately conservative against that 24: it already gives any
# arbiter path 23.28 ns, which is about four times the longest one, and it
# does not depend on the tick ratio being exactly right.
#
# SCOPE. -from u_arb -to u_arb only. The module's outputs (reset_n_oe,
# bg_n_oe and the rest) are combinational from these registers out to pads,
# and those pad paths stay fully constrained -- they are not relaxed here.
#
# This is not cosmetic. Before it, cnt[1] -> st.ST_REQ sat at +0.033 ns and
# the fitter was spending placement quality on it at full single-cycle
# urgency, in the same tiles as sdram_ctrl's address path.
# ---------------------------------------------------------------------------
set arb_regs [get_registers {bus_arbiter:u_arb|*}]
if {[get_collection_size $arb_regs] > 0} {
    set_multicycle_path -setup 4 -from $arb_regs -to $arb_regs
    set_multicycle_path -hold  3 -from $arb_regs -to $arb_regs
}

# ---------------------------------------------------------------------------
# fastmem_zii: rdata (clk_cap) -> fm_dout_r (clk_sys)
#
# sdram_ctrl captures DQ on clk_cap, whose phase is 240 deg (3880 ps), and
# fastmem latches that word into fm_dout_r on clk_sys at 0 deg. Taken at face
# value that is 5820 - 3880 = 1940 ps, and it is the only reason
# rdata[6]/rdata[3] -> fm_dout_r[*] show up at about -0.08.
#
# IT IS NOT A 1940 ps PATH. fastmem waits for REGISTERED ack, not ack_early:
# sdram_ctrl's own comment says rdata is captured "on this very edge" in
# S_RD_DONE and "the requester sees [ack] one cycle from now with that value
# standing on rdata". So the capture happens at 3880 ps of the S_RD_DONE
# cycle, ack is high through the following cycle, and fm_dout_r latches at the
# END of that following cycle -- 11640 ps after the S_RD_DONE edge. The data
# is stable for 11640 - 3880 = 7760 ps.
#
# -setup 2 moves the latch edge to exactly 11640 ps, which is 7760 ps of
# window: the real number, not a relaxation. -hold 1 puts the hold check back
# at the relationship it had before, as with the BIST counter above.
#
# THIS EXCEPTION IS ONLY HONEST WHILE fastmem TAKES ack, NOT ack_early. If the
# faster schedule is ever adopted to win back the wait state (see the note in
# fastmem_zii.v), the latch moves a full clk_sys earlier, the window really is
# 1940 ps, and THIS EXCEPTION MUST BE DELETED.
#
# THE SAME ARGUMENT, AND THE SAME PRECONDITION, NOW COVER main_top's
# sd_rdata_cap -- the loader's side of the identical crossing. It was
# unconditional at first and violated at -0.111, then -0.055, while fm_dout_r
# sat in the clear off the SAME rdata bits at the SAME phase. The difference
# was never placement: fm_dout_r latches on registered ack and had this
# exception, sd_rdata_cap latched every clk_sys and could not have it.
# main_top now gates sd_rdata_cap with sd_ack, which is sdram_ctrl's registered
# `ack` (ack_early is left unconnected there -- see main_top.v:1104), so the
# 11640 - 3880 = 7760 ps derivation above applies to it word for word.
#
# Do NOT extend this to a flop that loads unconditionally. An ungated flop
# latches on the very next clk_sys edge, the window really is 1940 ps, and the
# exception becomes the kind of lie that hides read corruption instead of
# describing it. The gate is the load-bearing part, not the -setup 2.
# ---------------------------------------------------------------------------
set fm_rdata [get_registers {sdram_ctrl:u_sdram|rdata[*]}]
set fm_dout  [get_registers {fastmem_zii:u_fastmem|fm_dout_r[*]}]
if {[get_collection_size $fm_rdata] > 0 && [get_collection_size $fm_dout] > 0} {
    set_multicycle_path -setup 2 -from $fm_rdata -to $fm_dout
    set_multicycle_path -hold  1 -from $fm_rdata -to $fm_dout
}

set sd_cap [get_registers {sd_rdata_cap[*]}]
if {[get_collection_size $fm_rdata] > 0 && [get_collection_size $sd_cap] > 0} {
    set_multicycle_path -setup 2 -from $fm_rdata -to $sd_cap
    set_multicycle_path -hold  1 -from $fm_rdata -to $sd_cap
} else {
    post_message -type critical_warning \
        "SDC: rdata/sd_rdata_cap did not both match -- the clk_cap crossing is unconstrained"
}

# ---------------------------------------------------------------------------
# sdram_bist: done -> the SDRAM port muxes
#
# bist_done selects which requester owns sdram_ctrl's port, so it is the select
# on all six mux groups (req, we, wr_valid, addr, wdata, byte_en) -- fanout 47.
# Each mux output then feeds sdram_ctrl's row comparator, which puts ONE EXTRA
# LOGIC LEVEL in front of a chain that was already five deep and already the
# design's tightest path (sdram_bist|addr[10] -> hit at +0.134 before fast RAM
# existed). Measured: six of the eight violated paths at seed 14 are
# done -> b_addr[*] -> Mux1x -> hit~1 -> hit~4 -> hit~7 -> hit, worst -0.287.
#
# WHY THIS IS A MODE BIT AND NOT DATA. sdram_bist drives `done <= 1'b0` in
# reset and `done <= 1'b1` when the sweep finishes, and NOWHERE ELSE -- it
# latches once and never clears. At the single instant it rises:
#
#   * the sweep has run 2^SWEEP_BITS = 65536 words, about 3 ms;
#   * bus_arbiter is still holding the Amiga in reset -- T_RESET is 150 ms --
#     so the CPU is not running, fm_space is low, and there is no fast RAM
#     access whose `hit` result could be read;
#   * sdram_ctrl is idle between the sweep's last access and the first real one.
#
# After that it is constant for the life of the power cycle. So nothing
# downstream of it is sampling changing data in normal operation.
#
# Two rather than false_path. The select is stable for roughly 26 million
# clk_sys cycles either side of its one transition, so 2 is conservative by
# seven orders of magnitude, and it keeps a BOUNDED check: if anyone ever makes
# done dynamic, this is 2x optimistic instead of infinitely so.
#
# SCOPE is -from done only. Its whole fanout is those six mode muxes plus the
# SD_CS status LED; no data path launches here. This goes when sdram_bist does
# after bring-up, along with the two guarded BIST exceptions above.
#
# NOT RELAXED, and deliberately so: fastmem_zii|saddr_r[*] -> hit and
# fastmem_zii|bstate.* -> sdram_we_n go through the same muxes but carry REAL
# per-access data. They stay fully constrained.
# ---------------------------------------------------------------------------
set bist_done_reg [get_registers {sdram_bist:u_bist|done}]
if {[get_collection_size $bist_done_reg] > 0} {
    set_multicycle_path -setup 2 -from $bist_done_reg
    set_multicycle_path -hold  1 -from $bist_done_reg
}

# ---------------------------------------------------------------------------
# MAPROM ENABLE -- rom_loader|ld_done and rom_loader|ld_ok
#
# THIS REPLACES THE mr_ctrl EXCEPTION, because mr_ctrl no longer exists. The
# control register and its board were removed: JP3 is the mapROM switch now,
# and main_top ties maprom_active = ld_done & ld_ok with maprom_load hard 0.
# The ENDPOINT is unchanged -- these still reach fastmem_zii|mr_space and on to
# sdram_we_n -- so the exception was retargeted rather than dropped.
#
# WHY THIS IS HONEST, AND WHY IT IS A STRONGER ARGUMENT THAN mr_ctrl'S
#
# mr_ctrl justified itself on 68000 bus-cycle serialisation: the register could
# only change as the result of a completed cycle, and any access able to
# observe the change was necessarily a later cycle, at least 16 clk_sys away.
# That was sound but it reasoned about the protocol.
#
# ld_done and ld_ok need no such reasoning. They are set ONCE, together, in
# rom_loader's S_FINISH, and cleared only by reset. Nothing else writes them.
# And while the loader is running, main_top holds the Amiga in reset:
#
#     rst_n_out_eff = reset_n_out & ~ld_busy
#
# so the CPU is not executing a bus cycle when they change. There is no access
# that can observe the transition, rather than merely no access that can
# observe it soon enough. After the load they never move again.
#
# Two rather than false_path, for the same reason as bist_done and as mr_ctrl
# before it: it keeps a BOUNDED check. If anyone ever drives maprom_active
# from something that moves per access, this is 2x optimistic instead of
# infinitely so.
#
# SCOPE is -from these two registers only. Their fanout into the memory decode
# is maprom_active -> fastmem_zii|mr_space -> fm_space, fm_sel_addr,
# dma_space_r. maprom_load is a constant 0 now, so mr_space folds from
#     mr_win_r && ((rw & maprom_active) | (~rw & maprom_load))
# to mr_win_r && rw && maprom_active -- one input fewer than when the mr_ctrl
# exception was written.
#
# NOT RELAXED, deliberately: fm_space also depends on owns_r, mr_win_r, as_n
# and dma_space_r, every one of which changes per access and reaches the same
# sdram_we_n endpoint. Those paths stay fully constrained. Only paths LAUNCHED
# by ld_done/ld_ok are relaxed.
#
# ld_done ALSO feeds rom_loader's own state machine, which is not quasi-static.
# That is fine: -from relaxes paths launched by these registers, and inside the
# loader everything they reach settles in the many idle clocks between one SPI
# byte and the next. The loader has no path anywhere near 5.820 ns.
#
# WHY THE GUARD FAILS LOUDLY
#
# The mr_ctrl version was load bearing -- the design missed setup without it --
# and this one inherits the same endpoint, so assume it still is until a build
# says otherwise. A hardcoded instance path would match nothing after a module
# rename and silently stop applying, and timing would fail again with no
# indication why. The wildcard has already survived three renames of the module
# that used to hold the old register (turbomem_zii -> bootrom_zii ->
# sfctrl_zii -> gone). Keep it a wildcard.
# ---------------------------------------------------------------------------
set mr_en_reg [get_registers {*|ld_done} ]
set mr_ok_reg [get_registers {*|ld_ok} ]
if {[get_collection_size $mr_en_reg] > 0 && [get_collection_size $mr_ok_reg] > 0} {
    set_multicycle_path -setup 2 -from $mr_en_reg
    set_multicycle_path -hold  1 -from $mr_en_reg
    set_multicycle_path -setup 2 -from $mr_ok_reg
    set_multicycle_path -hold  1 -from $mr_ok_reg
} else {
    post_message -type critical_warning "SDC: ld_done/ld_ok did not both match -- the mapROM multicycle did NOT apply. If rom_loader was renamed or those outputs were, update the get_registers patterns above; this exception replaced the old mr_ctrl one and is assumed load bearing."
}

# ---------------------------------------------------------------------------
# SDRAM INIT COMPLETE -- sdram_ctrl|init_done
#
# WHY THIS IS HONEST
#
# init_done is written in exactly two places: cleared by reset at
# sdram_ctrl.v:521, and set at 596 when the power-up sequence (precharge-all,
# the two refreshes, LOAD MODE REGISTER) finishes. It never clears again for
# the life of the power cycle. It gates the refresh interval timer (529) and
# drives `ready` (500).
#
# At the single instant it rises:
#   * the 100 us power-up wait plus the init sequence has run;
#   * bus_arbiter is still holding the Amiga in reset -- T_RESET is 150 ms --
#     so the CPU is not running and there is no access to disturb;
#   * sdram_ctrl is by construction between the init sequence and its first
#     real access.
#
# This is the same argument as sdram_bist|done above, and -setup 2 for the
# same reason: BOUNDED, so that if anyone ever makes init_done dynamic this
# is 2x optimistic rather than infinitely so.
#
# SCOPE is -from init_done only. It was the one path in the Slow 100C
# violation list (-0.260 to sdram_we_n) that did NOT come through `req`, and
# so was not fixed by registering the refresh decision in sdram_ctrl.
#
# NOT RELAXED: everything else reaching sdram_we_n and sdram_cas_n. Those now
# launch from the ref_go register or from S_DECIDE's registered dispatch, and
# they carry per-access data.
#
# Unlike the BIST exceptions this one does NOT go away after bring-up --
# init_done is part of the shipping controller.
# ---------------------------------------------------------------------------
set init_done_reg [get_registers {*|init_done}]
if {[get_collection_size $init_done_reg] > 0} {
    set_multicycle_path -setup 2 -from $init_done_reg
    set_multicycle_path -hold  1 -from $init_done_reg
} else {
    post_message -type critical_warning "SDC: no register matched the init_done pattern -- that multicycle did NOT apply. The design needs it to close setup."
}
