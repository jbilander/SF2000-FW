// ---------------------------------------------------------------------------
// pll171.v -- clock generation for the 24x / CL3 SDRAM experiment.
//
// Derived from pll85.v by changing three numbers and adding one output. Read
// that file's header first: the derivation of the VCO, the phase tap and the
// warning about the wizard all still apply, unchanged, because THE VCO IS THE
// SAME. Only the output dividers move.
//
//   M = 168, N = 1, VCO = 7.159091 x 168 = 1202.727 MHz   (NTSC, in range)
//
//     C0 = 7   -> 171.8182 MHz   SDRAM clock, out to U11 on P4
//     C1 = 28  ->  42.9545 MHz   CLKCPU, out to the 68SEC000 on K18
//     C2 = 7   -> 171.8182 MHz   clk_sys, internal logic
//     C3 = 7   -> 171.8182 MHz   read-data capture, internal   <-- NEW
//
// The 12x build used C = 14/28/14 off this same VCO. The phase step is
// therefore still 103.930 ps, and a tap count means the same thing here as it
// did there -- but it is now 6.4286 deg instead of 3.2143, because the period
// halved while the tap did not.
//
// WHY A FOURTH OUTPUT. At 11.640 ns one phase could serve both the SDRAM clock
// pin and the read capture; 7067 ps (68 taps, 218.57 deg) was the measured
// balance point. At 5.820 ns they pull apart: the write side needs the SDRAM
// edge roughly 7.25 to 10.77 ns after the launching clk_sys edge, the read side
// needs a capture edge inside a 3.52 ns eye, and the write-optimal phase lands
// the capture about 3.9 ns off that eye's centre. No single phase solves it, so
// c3 carries a phase chosen for reads alone. See the capture comment in
// sdram_ctrl.v.
//
// PHASES BELOW ARE STARTING VALUES, NOT MEASURED ONES.
//
//   c0  7275 ps = 70 taps = 450.00 deg (90.00 deg + one period)
//       the BALANCE POINT, found the same way 7067 was at 12x. The write side
//       wants the SDRAM edge in [t_co+tIS, t_co+Ts-tIH] = [6.50, 10.02] ns
//       after the launch edge; the read side wants it EARLY, because every
//       nanosecond of SDRAM clock delay comes straight off the 68000's data
//       deadline, which caps it at 8.05. The usable window is therefore
//       [6.50, 8.05] and its midpoint is 7.275, landing on 70 taps almost
//       exactly and giving +0.775 ns to each side.
//
//       An earlier draft used 6548 ps, the MINIMUM of the write eye rather
//       than the midpoint. It simulated with tIS violated on every command.
//
//   c3  3845 ps = 37 taps = 237.86 deg
//       the read eye centre, now computed from the FITTER'S OWN DELAYS rather
//       than my estimates: clock-to-pin 5.156, tAC 6.0 as constrained, pad-to-
//       register 1.708. That puts the data valid window at 31.779..34.099 ns
//       after the launch edge, centre 32.939, and 37 taps lands an edge on it
//       exactly.
//
//       THE FIRST VALUE WAS 21 TAPS (135 deg) AND IT WAS NOT MERELY
//       SUBOPTIMAL -- it put the nearest capture edge 1.656 ns off centre
//       against an eye only +/-1.16 ns wide, i.e. OUTSIDE THE EYE. It would
//       have captured garbage on silicon. The estimate that produced it
//       assumed the clock reached the SDRAM instantly; it takes 5.156 ns.
//
// t_co and the input path are ESTIMATES, exactly as they were at 12x before the
// sweep found 7067. The eye tolerates about +/-17 taps, so neither phase is
// knife-edge, but both want sweeping against the Fitter before anyone believes
// a slack number. Sweep c3 first: it is the one with no prior art.
//
// C0 still has to be the SDRAM clock -- only the C0 counter reaches the
// dedicated external clock output, and P4 is PLL1_CLKOUTp. c3 is internal, so
// it has no such restriction.
// ---------------------------------------------------------------------------

`timescale 1 ps / 1 ps

module pll171 (
    input  wire areset,
    input  wire inclk0,
    output wire c0,         // 171.8 MHz, 405.00 deg -- out to the SDRAM on P4
    output wire c1,         //  42.9 MHz,   0 deg   -- out to the 68SEC000, K18
    output wire c2,         // 171.8 MHz,   0 deg   -- internal logic
    output wire c3,         // 171.8 MHz,  90.00 deg -- read-data capture
    output wire locked
);

    wire [4:0] sub_wire0;
    wire       sub_wire1;
    wire [0:0] sub_wire5 = 1'h0;
    wire [1:0] sub_wire2 = {sub_wire5, inclk0};

    assign c0     = sub_wire0[0];
    assign c1     = sub_wire0[1];
    assign c2     = sub_wire0[2];
    assign c3     = sub_wire0[3];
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
        // c0 -- SDRAM clock pin. 7275 ps = 70 taps = 450.00 deg. See header.
        altpll_component.clk0_divide_by          = 1,
        altpll_component.clk0_duty_cycle         = 50,
        altpll_component.clk0_multiply_by        = 24,
        altpll_component.clk0_phase_shift        = "7275",

        // c1 -- CPU clock, unchanged.
        altpll_component.clk1_divide_by          = 1,
        altpll_component.clk1_duty_cycle         = 50,
        altpll_component.clk1_multiply_by        = 6,
        altpll_component.clk1_phase_shift        = "0",

        // c2 -- internal logic. Same factors c0 used to have, zero phase, so
        // clk_sys and clk_cpu stay edge-aligned exactly as before.
        altpll_component.clk2_divide_by          = 1,
        altpll_component.clk2_duty_cycle         = 50,
        altpll_component.clk2_multiply_by        = 24,
        altpll_component.clk2_phase_shift        = "0",

        // c3 -- read-data capture. 3845 ps = 37 taps = 237.86 deg. This is the
        // output that did not exist at 12x. STARTING VALUE: sweep it.
        altpll_component.clk3_divide_by          = 1,
        altpll_component.clk3_duty_cycle         = 50,
        altpll_component.clk3_multiply_by        = 24,
        altpll_component.clk3_phase_shift        = "3845",

        // Compensate the output that clocks the registers. That used to be c0
        // and is now c2; compensation shifts every output together, so the
        // 218.57 deg between c0 and c2 is unaffected either way.
        altpll_component.compensate_clock        = "CLK2",

        // 139683 ps = 7.15909 MHz, NTSC. Must agree with create_clock in
        // SF2000.sdc or every pass emits "PLL cross checking found
        // inconsistent PLL clock settings".
        altpll_component.inclk0_input_frequency  = 139683,
        altpll_component.intended_device_family  = "MAX 10",
        altpll_component.lpm_hint                = "CBX_MODULE_PREFIX=pll171",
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
        altpll_component.port_clk3               = "PORT_USED",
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
