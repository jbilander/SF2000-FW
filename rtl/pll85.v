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
// depends on switching rate of other design elements"). With about 230 ps of
// margin at the slow corner, that is not a trade worth making.
//
// So the SDRAM clock stays on c0 and the phase shift goes there. The internal
// 85 MHz clock moves to c2 at zero phase, which leaves clk_sys and clk_cpu
// edge-aligned exactly as they were before.
//
// THE PHASE NUMBER
//
// The SDRAM clock has to arrive 6.32 ns or more after the controller's launch
// edge for writes to meet tIS at the memory, and 6.84 ns or less for read data
// to still make setup at the capture flop. Measured, Slow 1200 mV 85 C:
//
//     phase 5.820 ns (a plain inversion)    writes -0.500   reads +1.017
//
// Both sides move one-for-one with the phase, so the window is 6.320 .. 6.837
// and the centre is 6.579. The PLL quantises phase to 1/8 of a VCO period;
// with M=96, N=1 the VCO is 687.273 MHz, so the step is 181.88 ps and 36 steps
// lands on 6.5476 ns -- 202.50 degrees exactly, no rounding error, and about
// +230 ps on the tighter side.
//
// 202.5 deg is 180 + 22.5: the old inversion plus one and a half steps. Under
// PAL the same bitstream gives 6.608 ns, because the shift is implemented as
// VCO taps and therefore scales with the input. PAL is the slower standard and
// gains margin on both sides, so constraining at NTSC covers both.
//
// IF A BUILD DISAGREES, read the achieved value back from the Fitter log:
//
//     Info (15099): Implementing clock multiplication of 12, clock division
//     of 1, and phase shift of 202 degrees (6548 ps) for ... wire_pll1_clk[0]
//
// and move by whole steps of 181.88 ps. 35 steps (6.3657 ns) and 37 steps
// (6.7295 ns) both still close, so there is one step of room either way.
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
//   c0 ......... mult 12, div 1, 50 %, phase shift 202.50 deg   -> CLK_SDRAM
//   c1 ......... mult  6, div 1, 50 %, phase shift   0.00 deg   -> CLKCPU
//   c2 ......... mult 12, div 1, 50 %, phase shift   0.00 deg   -> clk_sys
//
// Enter FACTORS, never target frequencies: a ratio keeps tracking the input, so
// one bitstream serves PAL and NTSC. A typed frequency pins it to one standard.
// ---------------------------------------------------------------------------

`timescale 1 ps / 1 ps

module pll85 (
    input  wire areset,
    input  wire inclk0,
    output wire c0,         // 85 MHz, +202.5 deg -- out to the SDRAM on P4
    output wire c1,         // 42 MHz,    0 deg   -- out to the 68SEC000 on K18
    output wire c2,         // 85 MHz,    0 deg   -- internal logic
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

        // c0 -- SDRAM clock. 6548 ps is 36 VCO taps; see the header.
        altpll_component.clk0_divide_by          = 1,
        altpll_component.clk0_duty_cycle         = 50,
        altpll_component.clk0_multiply_by        = 12,
        altpll_component.clk0_phase_shift        = "6548",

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
        // 202.5 deg between c0 and c2 is unaffected either way.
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
