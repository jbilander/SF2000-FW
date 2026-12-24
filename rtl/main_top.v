// ---------------------------------------------------------------------------
// main_top.v -- SF2000 Rev. 3A, MAX 10 port, MILESTONE 1: clock bring-up
//
// This is not the accelerator. It is the smallest design worth putting on a
// board, and it does two things:
//
//   1. Brings up the clock chain -- PLL lock, the 12x multiply, the 7 MHz grid
//      -- and reports how far it got on the SD LED.
//
//   2. Holds every bus buffer OFF, so the card is electrically inert in a
//      live machine.
//
// SAFE-IDLE PRINCIPLE
//
// Each control line below is driven to the same state its external resistor
// already asserts:
//
//   OE_ABUS     RN7 pulls up    -> drive high  -> U4/U5/U6 bank 1 isolated
//   OE_D_HIGH   RN7 pulls up    -> drive high  -> U7 high byte off
//   OE_D_LOW    RN7 pulls up    -> drive high  -> U7 low byte off
//   DATA_DIR    RN7 pulls up    -> drive high  -> A->B, card not driving Amiga
//   CP_BUF_OE   R25 pulls up    -> drive high  -> U14/U15 off
//   CP_D_DIR    R29 pulls down  -> drive low   -> B->A, FPGA off the header
//   CP_RESET    R28 pulls down  -> drive low   -> clockport device held reset
//
// Agreeing with the resistors is the point. There is then no transition at the
// instant CONF_DONE rises: each pin takes over a level the net was already at,
// so configuration is invisible to everything downstream.
//
// WHAT IS DELIBERATELY NOT DECLARED HERE
//
// Every other ball. Four FPGA pins sit directly on live Amiga bus lines through
// CBT channels whose /OE is strapped to GND and can never be turned off --
// T8 (/BR), V12 (/BGACK), U12 (/BG), T6 (/DTACK) -- and another dozen reach the
// backplane the same way through U4 bank 1, including V8 (/CFGOUT), V10 (/INT2)
// and V11 (/BOSS). Leaving them undeclared is safe ONLY because the project
// sets
//
//     set_global_assignment -name RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"
//
// Quartus's default for reserved pins is "As output driving ground". With the
// default, this bitstream would pull /BR, /BGACK, /DTACK, /CFGOUT and /INT2 to
// ground against whatever the motherboard is driving, from the moment it
// configures. Confirm that assignment is in SF2000.qsf before a programmed
// board goes into a machine for the first time.
//
// Expect roughly 150 "ignored assignment" warnings from the pin file for the
// balls this milestone does not use. That is correct and will shrink as the
// real top level grows back.
//
// EXPECTED BEHAVIOUR ON THE SD LED (J9)
//
//   dark           PLL has not locked. No 7 MHz reaching K12, or U17 is not
//                  producing it -- check CCK and CCKQ at U4 first.
//   fast flutter   PLL locked, grid not aligned. The 85 MHz is running but the
//                  C7M edge is not landing where the counter expects it.
//   slow blink     everything locked. The clock chain is good.
//
// The CPU is clocked from the PLL but will stall on its first bus cycle,
// because DTACK_CPU_n is not driven here and so is never asserted. That is
// intended: the 68SEC000 is a static design and waiting forever in S4 costs
// nothing. It cannot reach the Amiga bus either, because every buffer is off.
// ---------------------------------------------------------------------------

`default_nettype none

module main_top (
    // Clocks ---------------------------------------------------------------
    // Port names are the KiCad net names verbatim, so the schematic, the pin
    // file and this declaration cannot drift apart. Shortening C7M_3V3 to C7M
    // once already cost a compile: the assignment silently did not apply and
    // the Fitter put the 7 MHz input on K8 instead of K12.
    input  wire C7M_3V3,      // K12  7 MHz from U17 (CCK XNOR CCKQ), via R2
    output wire CLKCPU,       // K18  to the 68SEC000, via R4

    // Amiga bus isolation -- see the safe-idle table above -----------------
    output wire OE_ABUS,      // U8   U4/U5 bank 1 and U6 bank 1
    output wire OE_D_HIGH,    // R6   U7 2/OE, D8-D15
    output wire OE_D_LOW,     // P6   U7 1/OE, D0-D7
    output wire DATA_DIR,     // L18  U7 1DIR and 2DIR

    // Clockport ------------------------------------------------------------
    output wire CP_BUF_OE,    // B11  U14 and U15 /OE
    output wire CP_D_DIR,     // C11  U14 DIR
    output wire CP_RESET,     // D10  through U18 to J12 pin 40

    // The only thing a human can see ---------------------------------------
    output wire SD_CS         // A4   through U12 to the LED on J9
);

    // -----------------------------------------------------------------------
    // Clocks
    // -----------------------------------------------------------------------
    wire       clk_sys;       // 85.1255 MHz PAL
    wire       clk_cpu;       // 42.5627 MHz PAL
    wire       pll_locked;
    wire       grid_locked;
    wire [3:0] phase;
    wire       phase_zero;
    wire       c7m_rise;

    sf2000_clk #(
        .DIV       (12),
        .PHASE_OFS (0),       // measure against CLK7M on L8 and set properly
        .SLIP_TOL  (3),
        .LOCK_RUN  (15)
    ) u_clk (
        .C7M         (C7M_3V3),
        .clk_sys     (clk_sys),
        .clk_cpu     (clk_cpu),
        .pll_locked  (pll_locked),
        .phase       (phase),
        .phase_zero  (phase_zero),
        .grid_locked (grid_locked),
        .c7m_rise    (c7m_rise)
    );

    // Straight out to the CPU. The PLL output sweeps while it acquires, so the
    // 68SEC000 sees an out-of-spec clock for a few hundred microseconds at
    // power-on. It is a static part with no DRAM behind it and every buffer is
    // off, so there is nothing for that to disturb. When the real design starts
    // running cycles, hold the CPU in reset until grid_locked instead.
    assign CLKCPU = clk_cpu;

    // -----------------------------------------------------------------------
    // Safe idle
    // -----------------------------------------------------------------------
    assign OE_ABUS   = 1'b1;   // FET switches open
    assign OE_D_HIGH = 1'b1;   // transceiver high byte in high-Z
    assign OE_D_LOW  = 1'b1;   // transceiver low byte in high-Z
    assign DATA_DIR  = 1'b1;   // A -> B, pointing away from the Amiga bus

    assign CP_BUF_OE = 1'b1;   // both clockport transceivers in high-Z
    assign CP_D_DIR  = 1'b0;   // B -> A, FPGA off the header's data bus
    assign CP_RESET  = 1'b0;   // U18 pulls J12 pin 40 low, device held in reset

    // -----------------------------------------------------------------------
    // LED
    //
    // 85.1255 MHz / 2^26 = 1.27 Hz; / 2^23 = 10.1 Hz. SD_CS is active low and
    // U12 inverts it, so the LED is lit while SD_CS is low.
    //
    // SD_CS is also the card's DAT3/CS line. Toggling it is harmless here: no
    // clock is driven on SD_CLK, so the card sees no transaction.
    // -----------------------------------------------------------------------
    reg [25:0] tick = 26'd0;
    always @(posedge clk_sys)
        tick <= tick + 26'd1;

    assign SD_CS = !pll_locked  ? 1'b1          // dark
                 : !grid_locked ? ~tick[22]     // fast flutter
                                : ~tick[25];    // slow blink

endmodule

`default_nettype wire
