// ---------------------------------------------------------------------------
// sf2000_clk.v -- clock generation and the 7 MHz cycle grid
//
// Everything on this card is derived from the 7 MHz that U17 reconstructs as
// CCK XNOR CCKQ. That reaches ball K12 (CLK2p, a dedicated clock input) through
// R2. There is no free-running oscillator in play: X1 is deliberately not
// populated, so if the colour clocks stop, this design stops with them, which
// is the correct behaviour for a card that has to stay in step with Agnus.
//
//   PAL   7.09379 MHz x 24 = 170.2510 MHz,  /4 = 42.5627 MHz
//   NTSC  7.15909 MHz x 24 = 171.8182 MHz,  /4 = 42.9545 MHz
//
// 24x / CL3 BUILD. The SDRAM domain is now four times the CPU clock rather than
// two, which is what buys the zero-wait-state row-hit read; see the header of
// sdram_ctrl.v. The grid is still one tick per 7 MHz period, but there are now
// 24 of them per period instead of 12 -- note the width of `phase` below, which
// was 4 bits and had to grow. DIV[3:0] of 24 is 8, so a 4-bit phase would have
// wrapped the grid at a third of the period and nothing would have said so.
//
// The multiplier is fixed in the bitstream but the output tracks the input, so
// one build covers both standards and lands on the right speed by itself. That
// is the whole reason for multiplying the colour clock rather than fitting an
// oscillator.
//
// The grid counter below is adapted from the phase aligner in base64_gateware
// (rtl/base64_fx68k/base64_top.sv, section 3). Two lessons from that design are
// carried over deliberately, both of which were found the hard way there:
//
//   1. The counter FREE-RUNS and is only force-reloaded after SLIP_TOL
//      consecutive disagreements. An earlier version reloaded on every edge,
//      and a single jittery edge would emit two phase-0 ticks in a row or
//      swallow one.
//
//   2. Nothing locks until the clock is trustworthy. On Base64 the aligner
//      locked to the first matching edge after configuration, microseconds
//      before the external multiplier had settled, and every bus cycle was
//      then sampled off-grid. Here that is cheaper to fix: the PLL is inside
//      the FPGA and has a real `locked` output, so we gate on that instead of
//      on a timer.
//
// PHASE_OFS exists because the FPGA does not see the motherboard's colour clock
// directly. CCK and CCKQ cross U4's FET switch (~250 ps) and then U17's XNOR
// (~4-5 ns at 3.3 V) before reaching K12, so the edge here lags the backplane
// by something like 5 ns -- about half a cycle of the 85 MHz. That is a fixed
// offset, not jitter, so it belongs in a constant. Measure it once against the
// real CLK7M on ball L8 (goldfinger pin 7, present on machines that have it)
// and set this; the default of 0 assumes no compensation.
// ---------------------------------------------------------------------------

`default_nettype none

module sf2000_clk #(
    parameter DIV       = 24,   // PLL multiplier: clk_sys / C7M
    parameter PHASE_OFS = 0,    // grid phase at which the C7M edge is expected
    parameter SLIP_TOL  = 3,    // disagreements tolerated before a hard reload
    parameter LOCK_RUN  = 15    // consecutive good edges required to declare lock
) (
    input  wire       C7M,          // 7 MHz from U17, ball K12

    output wire       clk_sys,      // 171.8 MHz, internal logic
    output wire       clk_sdram_ps, // 171.8 MHz at +450.00 deg, out to U11 (P4)
    output wire       clk_cap,      // 171.8 MHz at +237.86 deg, read capture
    output wire       clk_cpu,      // 42.9 MHz, out to the 68SEC000 on K18
    output wire       pll_locked,   // the PLL's own lock flag

    output reg  [4:0] phase,        // 0 .. DIV-1, the cycle grid (5 bits: 24)
    output wire       phase_zero,   // one clk_sys tick per 7 MHz period
    output reg        grid_locked,  // grid is believed aligned to the backplane
    output wire       c7m_rise      // synchronised 7 MHz rising edge
);

    // -----------------------------------------------------------------------
    // PLL. rtl/pll85.v is hand-maintained -- it is NOT the wizard's output any
    // more, and re-running the wizard over it drops c2 and the phase shift on
    // c0 without breaking the build. Read the header of that file before
    // touching anything here; it carries the derivation and the wizard settings
    // needed to recreate it.
    //
    // Three outputs, and which counter carries which clock is forced by the
    // silicon rather than chosen:
    //
    //   c0  171.8 MHz  +450.00 deg -> CLK_SDRAM (P4)      7275 ps, 70 taps
    //   c1   42.9 MHz     0 deg    -> CLKCPU (K18)
    //   c2  171.8 MHz     0 deg    -> everything inside the FPGA
    //   c3  171.8 MHz  +237.86 deg -> read-data capture    3845 ps, 37 taps
    //
    // c3 is new at 24x and is NOT a tidy-up of c0: at 5.820 ns the write side
    // and the read side no longer share a workable phase. pll171.v's header has
    // the derivation. Both phases are starting values awaiting a Fitter sweep.
    //
    // c0 has to be the SDRAM clock because only C0 can reach the dedicated
    // external clock output; P4 is PLL1_CLKOUTp and anything else would get
    // there through the global network and general routing. The 218.57 deg
    // replaces what used to be a plain `~clk_sys` inversion in main_top, and
    // the exact value is the measured balance point between SDRAM write setup
    // and read setup -- not a round number. Do not tidy it.
    //
    // c2 is the old c0: same factors, zero phase. clk_sys and clk_cpu are
    // therefore still edge-aligned, and nothing in the grid logic below or in
    // the eventual bus interface sees any change.
    //
    // M=168, N=1, C=14/28/14 gives a VCO near 1202.7 MHz at NTSC, in range.
    // An earlier version of this comment said M=96, C=8/16, VCO 687 MHz. That
    // was wrong, and it mattered: it implies a 181.88 ps phase step when the
    // real one is 103.93 ps, so phase requests land on different taps than
    // predicted. The two figures the Fitter has reported, 6548 and 7067 ps,
    // are whole multiples only of 103.93.
    // -----------------------------------------------------------------------
    pll171 u_pll (
        .areset (1'b0),
        .inclk0 (C7M),
        .c0     (clk_sdram_ps), // shifted +450.00 deg; see pll171.v
        .c1     (clk_cpu),      // 42.5627 MHz PAL / 42.9545 NTSC
        .c2     (clk_sys),      // 170.251 MHz PAL / 171.818 NTSC
        .c3     (clk_cap),      // shifted +237.86 deg, read capture
        .locked (pll_locked)
    );

    // -----------------------------------------------------------------------
    // Synchronise C7M into the 85 MHz domain and find its rising edge.
    //
    // Three stages: [2] and [1] are used for the edge test so the comparison
    // only ever looks at flops that have had a full cycle to settle. C7M is a
    // genuine asynchronous input here -- it is the PLL's own reference, so it
    // has no defined phase relationship to the PLL output beyond what the loop
    // maintains, and across PAL/NTSC it is not even the same frequency.
    // -----------------------------------------------------------------------
    reg [2:0] c7m_s = 3'b000;
    always @(posedge clk_sys)
        c7m_s <= {c7m_s[1:0], C7M};

    assign c7m_rise = (c7m_s[2:1] == 2'b01);

    // -----------------------------------------------------------------------
    // The grid itself.
    //
    // phase increments every clk_sys and wraps at DIV-1, so it free-runs at the
    // 7 MHz rate whether or not the reference is behaving. A C7M edge that
    // arrives at the expected phase clears the slip counter. Edges that arrive
    // anywhere else accumulate, and only once SLIP_TOL of them have arrived in
    // a row without a single good one in between is the counter reloaded. One
    // noisy edge therefore changes nothing.
    // -----------------------------------------------------------------------
    reg [2:0] slip = 3'd0;
    reg [3:0] good = 4'd0;

    wire at_expected = (phase == PHASE_OFS[4:0]);
    wire reload      = c7m_rise && (slip == SLIP_TOL[2:0]) && !at_expected;

    assign phase_zero = (phase == 5'd0);

    always @(posedge clk_sys) begin
        if (!pll_locked) begin
            // Hold everything in reset while the PLL is acquiring. Its output
            // frequency sweeps during that window, so neither the grid nor the
            // slip history means anything yet.
            phase       <= PHASE_OFS[4:0];
            slip        <= 3'd0;
            good        <= 4'd0;
            grid_locked <= 1'b0;
        end else begin
            phase <= (phase == DIV[4:0] - 5'd1) ? 5'd0 : phase + 5'd1;

            if (c7m_rise) begin
                if (at_expected) begin
                    slip <= 3'd0;
                    if (good != LOCK_RUN[3:0]) begin
                        good        <= good + 4'd1;
                        grid_locked <= ((good + 4'd1) == LOCK_RUN[3:0]);
                    end
                end else begin
                    // A single bad edge drops lock immediately, and recovering
                    // costs LOCK_RUN good ones. A reference that flaps can
                    // therefore never present itself as locked, which is the
                    // asymmetry you want: slow to trust, quick to doubt.
                    good        <= 4'd0;
                    grid_locked <= 1'b0;
                    if (slip != SLIP_TOL[2:0]) slip <= slip + 3'd1;
                end

                if (reload) begin
                    // Resynchronise. The edge we are standing on is phase
                    // PHASE_OFS by definition, so the next clk_sys tick is the
                    // one after it.
                    phase <= PHASE_OFS[4:0] + 5'd1;
                    slip  <= 3'd0;
                    good  <= 4'd0;
                end
            end
        end
    end

endmodule

`default_nettype wire
