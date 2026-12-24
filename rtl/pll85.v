// ---------------------------------------------------------------------------
// pll85.v -- MAX 10 PLL for the SF2000, rev 3A
//
// This file replaces the ALTPLL wizard's output. It is a plain altpll
// instantiation with the parameters written out, and it is deliberately
// hand-maintained: the phase shift on c0 is a timing-closure result, not a
// preference, and burying it in a regenerated file is how it gets lost.
//
// KEEP A COPY OF THE WIZARD'S pll85.v BEFORE OVERWRITING. If you ever re-run
// the wizard it will overwrite this file and silently drop c2 and the phase
// shift, and the design will still build -- it will just fail timing again.
//
// WHY c0 IS THE SDRAM CLOCK AND NOT THE INTERNAL ONE
//
// From the MAX 10 Clocking and PLL User Guide: "Only the C0 output counter can
// feed the dedicated external clock outputs without going through the GCLK."
// CLK_SDRAM leaves the chip on P4, which is PLL1_CLKOUTp, and the Fitter
// promotes it to CLKCTRL_PLL1E0 -- the dedicated path. Any other counter would
// reach that pin through the global clock network and general routing, which is
// what warning 15064 already complains about for CLKCPU ("jitter performance
// depends on switching rate of other design elements"). Confirmed in the fit:
// c0 takes PLL1E0 and no global clock at all, because it drives nothing inside
// the chip.
//
// So the SDRAM clock stays on c0 and the phase shift goes there. The internal
// 85 MHz clock is c2 at zero phase, which leaves clk_sys and clk_cpu
// edge-aligned exactly as they were before any of this.
//
// THE PHASE NUMBER: 7067 ps = 218.57 degrees = 68 taps
//
// Writes need the SDRAM clock LATE so the memory meets tIS. Reads need it
// EARLY so data still makes setup at the capture flop. The two move
// one-for-one with the phase in opposite directions, so there is exactly one
// best value and it sits wherever the two slacks are equal. Measured at
// Slow 1200 mV 85 C, reads and writes reported separately by timing_split.tcl:
//
//     5820 ps  (a plain inversion)   writes -0.500   reads  +1.017
//     6548 ps  (63 taps)             writes +0.391   reads  +1.373
//     7067 ps  (68 taps)             writes +0.911   reads  +0.853   <- here
//
// The first row is what `~clk_sys` in main_top used to give: writes missed by
// half a nanosecond. 63 taps was the first value that closed. It closed with
// writes binding at +0.391 while reads idled at +1.373 -- nearly a nanosecond
// of margin sitting on the side that was not limiting anything. Moving 519 ps
// from reads to writes brings both to about +0.88.
//
// 68 taps is the OPTIMUM, not just an improvement. The true balance point is
// +0.882 at 7039 ps; 67 taps gives +0.798 and 69 gives +0.759, so neither
// neighbour is better and the quantisation will not let you closer. 0.391 ->
// 0.853 is 2.18x on the binding side for one changed number.
//
// A single worst-case number per clock domain -- which is all the compilation
// log prints -- cannot show any of this. It reported 0.391 and said nothing
// about the 1.373 going to waste beside it.
//
// RESOLUTION. Phase quantises to 1/8 of a VCO period. Two Fitter reports fix
// the step empirically: 6548 and 7067 ps are both whole multiples only of
// 103.93 ps, at 63 and 68 steps. That puts the VCO near 1202.7 MHz, so
// M=168, N=1, C=14/28/14 -- NOT the M=96, C0=8, 687 MHz that this project's
// comments claimed for the old two-output PLL. Requesting 7093 got 7067 back,
// rounded down to the nearest tap; 7067 is written here so that the stated
// value and the implemented one agree.
//
// Under PAL the same bitstream gives 7132 ps, because the shift is VCO taps
// and so scales with the input. PAL is the slower standard and gains margin on
// both sides, which is why constraining at NTSC covers both.
//
// HOLD is not a limit here. Write hold needs phase <= tCK - tIH = 10840 ps,
// and the measured hold slack on this clock is +5.030 at the slow corner.
//
// WHAT NOW LIMITS WRITES, AND WHY IT IS NOT A PACKING PROBLEM
//
// The binding write path is dq_out[3] -> DQ3 at +0.911, with dq_out[8] -> DQ8
// at +0.953 and then a 1.79 ns gap to everything else. I previously called
// that a register packing refusal. THAT WAS WRONG, and the full path report
// says so: dq_out[3] sits in DDIOOUTCELL_X11_Y0_N25, so it is packed, and all
// 70 FAST_*_REGISTER assignments are honoured (16 input + 54 output).
//
// The entire 2.4 ns lives in one stage, the pad buffer itself:
//
//     DQ3~output|o   4.471 ns        ordinary DQ pin   2.075 ns
//
// while OE-to-output on the very same pads is normal (DQ3 2.501, DQ15 2.511).
// DQ3 is U6 = VREFB3N0 and DQ8 is R1 = VREFB2N0 -- the only two of the sixteen
// DQ balls that are also bank VREF pins. Whether the mechanism is the VREF
// network's capacitance hanging off those pads or something else inside the
// buffer, it is a property of the PAD and no assignment will change it. Drive
// strength cannot be the answer either: see the note in main_top.qsf.
//
// So the remaining lever is the board. Moving DQ3/DQ8 to ordinary pads would
// leave writes bounded by the dq_oe paths at +2.702; re-balancing the phase
// afterwards (9 taps less, 6132 ps) would put both sides near +1.77, roughly
// double what this file achieves. That is a two-via layout change, deferred
// but not dismissed.
//
// IF A BUILD DISAGREES, read the achieved value back from the Fitter log:
//
//     Info (15099): Implementing clock multiplication of 12, clock division
//     of 1, and phase shift of 219 degrees (7067 ps) for ... wire_pll1_clk[0]
//
// then re-run timing_split.tcl rather than trusting the single worst-case
// number, and move in whole taps of 103.93 ps.
//
// EQUIVALENT WIZARD SETTINGS, if this ever has to be regenerated
//
//   IP Catalog -> Basic Functions -> Clocks; PLLs and Resets -> PLL -> ALTPLL
//   Output file name ........... pll85
//   Device family .............. MAX 10
//   inclk0 frequency ........... 7.15909 MHz      (NTSC -- match SF2000.sdc)
//   PLL type ................... select automatically
//   Operation mode ............. normal, compensate c2
//   areset ..................... keep      locked ..... keep
//   c0 ......... mult 12, div 1, 50 %, phase shift 7067 ps      -> CLK_SDRAM
//   c1 ......... mult  6, div 1, 50 %, phase shift    0 ps      -> CLKCPU
//   c2 ......... mult 12, div 1, 50 %, phase shift    0 ps      -> clk_sys
//
// Enter FACTORS, never target frequencies: a ratio keeps tracking the input, so
// one bitstream serves PAL and NTSC. A typed frequency pins it to one standard.
// ---------------------------------------------------------------------------

`timescale 1 ps / 1 ps

module pll85 (
    input  wire areset,
    input  wire inclk0,
    output wire c0,         // 85 MHz, +218.57 deg -- out to the SDRAM on P4
    output wire c1,         // 42 MHz,    0 deg    -- out to the 68SEC000, K18
    output wire c2,         // 85 MHz,    0 deg    -- internal logic
    output wire locked
);

    wire [4:0] sub_wire0;
    wire       sub_wire1;
    wire [0:0] sub_wire5 = 1'h0;
    wire [1:0] sub_wire2 = {sub_wire5, inclk0};

    assign c0     = sub_wire0[0];
    assign c1     = sub_wire0[1];
    assign c2     = sub_wire0[2];
    assign locked = sub_wire1;

    altpll altpll_component (
        .areset             (areset),
        .inclk              (sub_wire2),
        .clk                (sub_wire0),
        .locked             (sub_wire1),
        .activeclock        (),
        .clkbad             (),
        .clkena             ({6{1'b1}}),
        .clkloss            (),
        .clkswitch          (1'b0),
        .configupdate       (1'b0),
        .enable0            (),
        .enable1            (),
        .extclk             (),
        .extclkena          ({4{1'b1}}),
        .fbin               (1'b1),
        .fbmimicbidir       (),
        .fbout              (),
        .fref               (),
        .icdrclk            (),
        .pfdena             (1'b1),
        .phasecounterselect ({4{1'b1}}),
        .phasedone          (),
        .phasestep          (1'b1),
        .phaseupdown        (1'b1),
        .pllena             (1'b1),
        .scanaclr           (1'b0),
        .scanclk            (1'b0),
        .scanclkena         (1'b1),
        .scandata           (1'b0),
        .scandataout        (),
        .scandone           (),
        .scanread           (1'b0),
        .scanwrite          (1'b0),
        .sclkout0           (),
        .sclkout1           (),
        .vcooverrange       (),
        .vcounderrange      ()
    );

    defparam
        altpll_component.bandwidth_type          = "AUTO",

        // c0 -- SDRAM clock. 7067 ps is 68 VCO taps; see the header. This is
        // the measured optimum, NOT a round number, and not a guess.
        altpll_component.clk0_divide_by          = 1,
        altpll_component.clk0_duty_cycle         = 50,
        altpll_component.clk0_multiply_by        = 12,
        altpll_component.clk0_phase_shift        = "7067",

        // c1 -- CPU clock, unchanged.
        altpll_component.clk1_divide_by          = 1,
        altpll_component.clk1_duty_cycle         = 50,
        altpll_component.clk1_multiply_by        = 6,
        altpll_component.clk1_phase_shift        = "0",

        // c2 -- internal logic. Same factors c0 used to have, zero phase, so
        // clk_sys and clk_cpu stay edge-aligned exactly as before.
        altpll_component.clk2_divide_by          = 1,
        altpll_component.clk2_duty_cycle         = 50,
        altpll_component.clk2_multiply_by        = 12,
        altpll_component.clk2_phase_shift        = "0",

        // Compensate the output that clocks the registers. That used to be c0
        // and is now c2; compensation shifts every output together, so the
        // 218.57 deg between c0 and c2 is unaffected either way.
        altpll_component.compensate_clock        = "CLK2",

        // 139683 ps = 7.15909 MHz, NTSC. Must agree with create_clock in
        // SF2000.sdc or every pass emits "PLL cross checking found
        // inconsistent PLL clock settings".
        altpll_component.inclk0_input_frequency  = 139683,
        altpll_component.intended_device_family  = "MAX 10",
        altpll_component.lpm_hint                = "CBX_MODULE_PREFIX=pll85",
        altpll_component.lpm_type                = "altpll",
        altpll_component.operation_mode          = "NORMAL",
        altpll_component.pll_type                = "AUTO",
        altpll_component.self_reset_on_loss_lock = "OFF",
        altpll_component.width_clock             = 5,

        altpll_component.port_areset             = "PORT_USED",
        altpll_component.port_inclk0             = "PORT_USED",
        altpll_component.port_locked             = "PORT_USED",
        altpll_component.port_clk0               = "PORT_USED",
        altpll_component.port_clk1               = "PORT_USED",
        altpll_component.port_clk2               = "PORT_USED",

        altpll_component.port_activeclock        = "PORT_UNUSED",
        altpll_component.port_clkbad0            = "PORT_UNUSED",
        altpll_component.port_clkbad1            = "PORT_UNUSED",
        altpll_component.port_clkloss            = "PORT_UNUSED",
        altpll_component.port_clkswitch          = "PORT_UNUSED",
        altpll_component.port_configupdate       = "PORT_UNUSED",
        altpll_component.port_fbin               = "PORT_UNUSED",
        altpll_component.port_inclk1             = "PORT_UNUSED",
        altpll_component.port_pfdena             = "PORT_UNUSED",
        altpll_component.port_phasecounterselect = "PORT_UNUSED",
        altpll_component.port_phasedone          = "PORT_UNUSED",
        altpll_component.port_phasestep          = "PORT_UNUSED",
        altpll_component.port_phaseupdown        = "PORT_UNUSED",
        altpll_component.port_pllena             = "PORT_UNUSED",
        altpll_component.port_scanaclr           = "PORT_UNUSED",
        altpll_component.port_scanclk            = "PORT_UNUSED",
        altpll_component.port_scanclkena         = "PORT_UNUSED",
        altpll_component.port_scandata           = "PORT_UNUSED",
        altpll_component.port_scandataout        = "PORT_UNUSED",
        altpll_component.port_scandone           = "PORT_UNUSED",
        altpll_component.port_scanread           = "PORT_UNUSED",
        altpll_component.port_scanwrite          = "PORT_UNUSED",
        altpll_component.port_clk3               = "PORT_UNUSED",
        altpll_component.port_clk4               = "PORT_UNUSED",
        altpll_component.port_clk5               = "PORT_UNUSED",
        altpll_component.port_clkena0            = "PORT_UNUSED",
        altpll_component.port_clkena1            = "PORT_UNUSED",
        altpll_component.port_clkena2            = "PORT_UNUSED",
        altpll_component.port_clkena3            = "PORT_UNUSED",
        altpll_component.port_clkena4            = "PORT_UNUSED",
        altpll_component.port_clkena5            = "PORT_UNUSED",
        altpll_component.port_extclk0            = "PORT_UNUSED",
        altpll_component.port_extclk1            = "PORT_UNUSED",
        altpll_component.port_extclk2            = "PORT_UNUSED",
        altpll_component.port_extclk3            = "PORT_UNUSED";

endmodule
