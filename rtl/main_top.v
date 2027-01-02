// ---------------------------------------------------------------------------
// main_top.v -- SF2000 Rev. 3A, MAX 10 port, MILESTONE 2: clocks + SDRAM
//
// Milestone 1 brought up the clock chain and held the card inert. This adds the
// SDRAM controller and a self test, and is still not the accelerator: the Amiga
// bus stays isolated, the CPU still has no DTACK, and nothing here touches the
// backplane.
//
// WHAT THIS BUILD IS FOR
//
// Three numbers that cannot be got any other way, all of which have to be right
// before a PCB is ordered:
//
//   1. Resource cost of sdram_ctrl, to settle 10M02 (2K LE) against 10M04.
//      Subtract sdram_bist, which is scaffolding -- read the Fitter's
//      hierarchy report, not just the total.
//   2. Whether the 85 MHz internal paths close with the SDRAM in the design,
//      at the real ball placement rather than wherever the Fitter likes.
//   3. Whether 39 more pins can actually be placed as sf2000_rev3a_pins.tcl
//      assigns them. Milestone 1 proved 10 pins. This proves 49.
//
// SDRAM CLOCK
//
// CLK_SDRAM (P4) is driven straight from the PLL's c0, which carries a
// +218.57 degree phase shift -- 7067 ps, 68 VCO taps. The memory sees its
// rising edge 7.067 ns after the controller launches, where a plain
// `~clk_sys` inversion gave 5.820 ns.
//
// That number is a measured optimum and the derivation lives in the header of
// rtl/pll85.v. The short version: writes need the memory's clock late to meet
// tIS, reads need it early to make setup at the capture flop, the two move
// one-for-one in opposite directions, and 68 taps is the tap nearest where
// they are equal. Measured at Slow 1200 mV 85 C:
//
//     inversion, 5820 ps    writes -0.500   reads +1.017
//     68 taps,   7067 ps    writes +0.911   reads +0.853
//
// Writes are now limited by dq_out[3] -> DQ3 and dq_out[8] -> DQ8, which are
// 2.4 ns slower than the other fourteen in the pad buffer alone. That is a
// property of those two pads (U6 and R1 are the bank VREF pins) and no
// assignment changes it; moving them in the layout is the only remaining
// lever, and it is worth about 2x. See pll85.v and main_top.qsf.
//
// P4 is PLL1_CLKOUTp, the dedicated external PLL output, and WE_SDRAM sits on
// its complement N4. Those are NOT mutually exclusive, which an earlier version
// of this comment had wrong: the Fitter promotes CLK_SDRAM to CLKCTRL_PLL1E0
// and still places WE_SDRAM on N4 as an ordinary I/O, in every build since the
// controller landed. Keeping this clock on c0 is what preserves the promotion,
// because only C0 can reach that output without going through the global clock
// network -- again, see pll85.v.
//
// SAFE-IDLE PRINCIPLE (unchanged from milestone 1)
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
// There is then no transition at the instant CONF_DONE rises: each pin takes
// over a level the net was already at, so configuration is invisible downstream.
//
// RESERVED PINS -- STILL THE DANGEROUS ONE
//
// Four FPGA balls sit directly on live Amiga bus lines through CBT channels
// whose /OE is strapped to GND and can never be turned off -- T8 (/BR),
// V12 (/BGACK), U12 (/BG), U6 (/DTACK) -- and a dozen more reach the backplane
// through U4 bank 1, including V8 (/CFGOUT), V10 (/INT2) and V11 (/BOSS).
// Leaving them undeclared is safe ONLY because the project sets
//
//     set_global_assignment -name RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"
//
// Quartus's default is "As output driving ground", which would pull /BR,
// /BGACK, /DTACK, /CFGOUT and /INT2 low against the motherboard from the moment
// this configures. Confirm that assignment is in main_top.qsf before a
// programmed board goes into a machine.
//
// EXPECTED BEHAVIOUR ON THE SD LED (J9)
//
//   dark             PLL has not locked. Check CCK and CCKQ at U4, then U17.
//   fast flutter     PLL locked, 7 MHz grid not aligned.
//   medium blink     grid locked, SDRAM still running its power-up sequence.
//   slow blink       self test running.
//   SOLID LIT        self test passed. Every word in the sweep read back.
//   irregular stutter  self test FAILED. fail_addr/fail_got/fail_want hold the
//                      first mismatch; bring them out on spare pins or read
//                      them with the In-System Sources and Probes tap.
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

    // SDRAM U11 (AS4C16M16SA-6) --------------------------------------------
    // Individually declared, not a vector, because the pin file assigns by
    // KiCad net name: "-to DQ0", not "-to DQ[0]". A vector port would leave
    // all 39 of these unassigned and the Fitter would scatter them.
    output wire A0_SDRAM,     // N7
    output wire A1_SDRAM,     // M7
    output wire A2_SDRAM,     // L7
    output wire A3_SDRAM,     // N8
    output wire A4_SDRAM,     // P3
    output wire A5_SDRAM,     // P2
    output wire A6_SDRAM,     // T4
    output wire A7_SDRAM,     // P5
    output wire A8_SDRAM,     // R5
    output wire A9_SDRAM,     // T3
    output wire A10_SDRAM,    // K8   also CLK1n -- output here, not a clock in
    output wire A11_SDRAM,    // R3
    output wire BA0_SDRAM,    // M2
    output wire BA1_SDRAM,    // L3
    output wire CS_SDRAM,     // M4
    output wire RAS_SDRAM,    // M1
    output wire CAS_SDRAM,    // N3
    output wire WE_SDRAM,     // N4   PLL_L_CLKOUTn -- see the note above
    output wire CKE_SDRAM,    // T5
    output wire CLK_SDRAM,    // P4   PLL_L_CLKOUTp
    output wire LDQM_SDRAM,   // N1
    output wire UDQM_SDRAM,   // P1
    inout  wire DQ0,          // V3
    inout  wire DQ1,          // U5
    inout  wire DQ2,          // V4
    inout  wire DQ3,          // U6
    inout  wire DQ4,          // V5
    inout  wire DQ5,          // U7
    inout  wire DQ6,          // V6
    inout  wire DQ7,          // V7
    inout  wire DQ8,          // R1
    inout  wire DQ9,          // R2
    inout  wire DQ10,         // T1
    inout  wire DQ11,         // T2
    inout  wire DQ12,         // U1
    inout  wire DQ13,         // U2
    inout  wire DQ14,         // V2
    inout  wire DQ15,         // U3

    // Bus arbitration and system control -----------------------------------
    // The five inouts are open collector on the Amiga: the FPGA only ever
    // pulls them low, and releases to let the pull-up win.
    input  wire BGACK_3V3,    // V12  a Zorro master has the bus
    input  wire BG_CPU_3V3,   // D18  /BG back from our own 68SEC000
    output wire BR_CPU_3V3,   // E17  /BR out to our own 68SEC000
    inout  wire RST_3V3,      // F18  one net, shared by BOTH CPUs
    inout  wire HLT_3V3,      // E18
    inout  wire BR_3V3,       // T8
    inout  wire BG_3V3,       // U12
    inout  wire BOSS_3V3,     // V11  47k pulldown R30 on the +5V side

    // 6800 synchronous bus ---------------------------------------------------
    inout  wire E_3V3,        // L17  driven ONLY with an empty socket
    inout  wire VMA_3V3,      // U13  open collector, released when not owning
    input  wire VPA_3V3,      // V13  Gary answers a 6800 cycle with this
    input  wire AS_CPU_3V3,   // K17  our own 68SEC000's /AS
    input  wire RW_3V3,       // C18
    input  wire JP2,          // R10  closed (low) = generate E; 10k to 3V3 (R26)
    input  wire JP1,          // G1   7 MHz / turbo; parked, turbo not built yet
    input  wire JP3,          // V10  closed (low) = mapROM from U9; 10k to 3V3 (R27)

    // U9 / RP2354A SPI bus ---------------------------------------------------
    // SCLK, MOSI and SS_W25Q16 are INOUT because J15 lets an external
    // programmer drive them. PROG_DET (10k pulldown R23, so active HIGH) says
    // one is attached and spi_port releases those three. SS_RP2354 stays a
    // plain output and is driven HIGH throughout: it has no pull-up anywhere
    // in the BOM, so releasing it would let it float low and hand the
    // programmer's traffic to the RP2354A as well.
    inout  wire SCLK,         // B17
    inout  wire MOSI,         // C17  IO0
    input  wire MISO,         // B18  IO1
    inout  wire SS_W25Q16,    // B16
    output wire SS_RP2354,    // A17
    input  wire PROG_DET,     // D12  high = programmer on J15
    input  wire IRQ_RP2354,   // D13  parked until the RP2354A link exists

    // Cycle pass-through and interrupt acknowledge ---------------------------
    inout  wire AS_MB_3V3,    // T7   through U6 bank 1
    // Bidirectional from step 3b-ii's DMA support. READ to forward the
    // motherboard's answer to our CPU; DRIVEN LOW, never high, to answer a
    // Zorro master whose DMA lands in fast RAM. U6 channel 2's /OE is
    // strapped to GND, so this ball is tied to the live Amiga /DTACK with no
    // isolation and must be treated as open collector.
    inout  wire DTACK_MB_3V3, // U6   the motherboard's answer
    output wire DTACK_CPU_3V3,// D17  straight to U10 pin 2, no buffer
    input  wire FC0_3V3,      // M17  function code; 111 = interrupt acknowledge
    input  wire FC1_3V3,      // M18
    input  wire FC2_3V3,      // J16
    input  wire UDS_3V3,      // C14  byte lanes, for `lanes` below
    input  wire LDS_3V3,      // C13
    input  wire A1_3V3,       // P16  A[3:1] is the autovector level
    input  wire A2_3V3,       // P18
    input  wire A3_3V3,       // P17

    // A23-A4. Needed from step 3b-ii on: fast RAM decodes the 1 MB region from
    // A[23:20], the slot offset from A[19:1], and autoconfig matches $E8xxxx.
    // There is deliberately no A0 -- the 68000 has none, the byte is selected
    // by /UDS and /LDS, and the netlist confirms A0_3V3 never leaves the board.
    input  wire A4_3V3,       // R18
    input  wire A5_3V3,       // R17
    input  wire A6_3V3,       // T18
    input  wire A7_3V3,       // T17
    input  wire A8_3V3,       // U18
    input  wire A9_3V3,       // R16
    input  wire A10_3V3,      // T16
    input  wire A11_3V3,      // T15
    input  wire A12_3V3,      // U17
    input  wire A13_3V3,      // V17
    input  wire A14_3V3,      // U16
    input  wire A15_3V3,      // V16
    input  wire A16_3V3,      // U15
    input  wire A17_3V3,      // V15
    input  wire A18_3V3,      // V14
    input  wire A19_3V3,      // T14
    input  wire A20_3V3,      // T13
    input  wire A21_3V3,      // T12
    input  wire A22_3V3,      // T11
    input  wire A23_3V3,      // T10

    // S1, the fast RAM size strap. RN1 pulls all four up, so an OPEN switch
    // reads 1 and counts as 2 MB present. See fastmem_zii's header: the size
    // is a POPCOUNT, which is what makes it order-independent.
    input  wire RAMSZ0,       // H1
    input  wire RAMSZ1,       // J1
    input  wire RAMSZ2,       // K2
    input  wire RAMSZ3,       // K1

    // Zorro II autoconfig chain. R21 pulls CFGIN to +5V at J2.
    input  wire CFGIN_3V3,    // U9
    output wire CFGOUT_3V3,   // V8

    // Local 3V3 data bus. THREE things can drive this net: U7's B side, U10
    // (our own 68SEC000) and us. bus_buffers below is what keeps that from
    // being a fight -- see its header.
    inout  wire D0_3V3,        // C15
    inout  wire D1_3V3,        // C16
    inout  wire D2_3V3,        // D14
    inout  wire D3_3V3,        // E14
    inout  wire D4_3V3,        // E15
    inout  wire D5_3V3,        // E16
    inout  wire D6_3V3,        // F16
    inout  wire D7_3V3,        // F15
    inout  wire D8_3V3,        // G15
    inout  wire D9_3V3,        // G16
    inout  wire D10_3V3,       // H16
    inout  wire D11_3V3,       // H15
    inout  wire D12_3V3,       // J15
    inout  wire D13_3V3,       // K15
    inout  wire D14_3V3,       // K16
    inout  wire D15_3V3,       // L16

    // The only thing a human can see ---------------------------------------
    output wire SD_CS         // A4   through U12 to the LED on J9
);

    // -----------------------------------------------------------------------
    // Clocks
    // -----------------------------------------------------------------------
    wire       clk_sys;       // 170.251 MHz PAL / 171.818 MHz NTSC
    wire       clk_sdram_ps; // the same, shifted +450.00 deg, for U11
    wire       clk_cap;      // the same, shifted +237.86 deg, read capture
    wire       clk_cpu;      // a quarter of it, out to the 68SEC000
    wire       pll_locked;
    wire       grid_locked;
    wire [4:0] phase;        // 5 bits now: the grid is 24 ticks, not 12
    wire       phase_zero;
    wire       c7m_rise;

    sf2000_clk #(
        .DIV       (24),
        .PHASE_OFS (0),       // measure against CLK7M on L8 and set properly
        .SLIP_TOL  (3),
        .LOCK_RUN  (15)
    ) u_clk (
        .C7M         (C7M_3V3),
        .clk_sys     (clk_sys),
        .clk_sdram_ps(clk_sdram_ps),
        .clk_cap     (clk_cap),
        .clk_cpu     (clk_cpu),
        .pll_locked  (pll_locked),
        .phase       (phase),
        .phase_zero  (phase_zero),
        .grid_locked (grid_locked),
        .c7m_rise    (c7m_rise)
    );

    assign CLKCPU = clk_cpu;

    // -----------------------------------------------------------------------
    // Reset
    //
    // Held until the PLL locks, because sdram_ctrl's power-up sequence counts
    // clocks: T_INIT_US is converted to cycles using CLK_HZ, so running it
    // while the PLL is still sweeping would time the 100 us wait and the init
    // refreshes against a frequency that is not the one assumed, and load the
    // mode register early. Four stages of de-assertion keep it synchronous.
    // -----------------------------------------------------------------------
    reg [3:0] rst_sr = 4'hF;
    always @(posedge clk_sys) begin
        if (!pll_locked) rst_sr <= 4'hF;
        else             rst_sr <= {rst_sr[2:0], 1'b0};
    end
    wire sys_reset = rst_sr[3];

    // -----------------------------------------------------------------------
    // Bus arbitration
    //
    // CLOCKING. bus_arbiter's timers are counted in 7.159 MHz ticks, not in
    // clk cycles -- T_SETTLE/T_ARB_TO/T_RESET are 10/20/150 ms at 7 MHz and
    // its cnt is 22 bits. Re-scaling them for 171.818 MHz would need 25 bits.
    // So it runs on clk_sys and steps on c7m_rise instead, which keeps the
    // whole design in one clock domain: nothing to analyse between the
    // arbiter and the rest, and no synchroniser needed on bus_owned.
    //
    // SYNCHRONISERS. The module takes its bus inputs already synchronised --
    // that is what the _q suffix on its ports means -- so the two stages live
    // here. They run at full clk_sys rate and the arbiter samples them on the
    // tick, which settles them far sooner than a 7 MHz synchroniser would.
    //
    // BOSS is deliberately NOT synchronised: it is a static machine-type
    // strap, read once after the settle delay. A B2000 has a 4k7 pull-up on
    // it; R30 on the +5V side pulls it low on an A500, where edge pin 20 is
    // N.C. The MAX 10 has no internal pull-down, which is why R30 exists --
    // see the rev 3A README.
    // -----------------------------------------------------------------------
    reg [1:0] sy_reset = 2'b00, sy_bg = 2'b11, sy_br = 2'b11;
    reg [1:0] sy_bgack = 2'b11, sy_bg68 = 2'b11;
    always @(posedge clk_sys) begin
        sy_reset <= {sy_reset[0], RST_3V3};
        sy_bg    <= {sy_bg[0],    BG_3V3};
        sy_br    <= {sy_br[0],    BR_3V3};
        sy_bgack <= {sy_bgack[0], BGACK_3V3};
        sy_bg68  <= {sy_bg68[0],  BG_CPU_3V3};
    end

    wire bus_owned, dma_active, dma_capable, took_bus, running, arb_sane;
    wire relayed, master_took, cpu_present;
    wire reset_n_out, reset_n_oe, hlt_n_out, hlt_n_oe;
    wire br_n_out, br_n_oe, bg_n_out, bg_n_oe, boss_n_out, boss_n_oe;

    bus_arbiter u_arb (
        .clk           (clk_sys),
        .tick          (c7m_rise),
        .reset_q       (sy_reset[1]),
        .bg_q          (sy_bg[1]),
        .br_q          (sy_br[1]),
        .bgack_q       (sy_bgack[1]),
        .bg68_q        (sy_bg68[1]),
        .boss_n_in     (BOSS_3V3),
        .e_ready       (e_ready),
        .bus_owned     (bus_owned),
        .dma_active    (dma_active),
        .dma_capable   (dma_capable),
        .took_bus      (took_bus),
        .running       (running),
        .sane          (arb_sane),
        .relayed       (relayed),
        .master_took   (master_took),
        .cpu_present   (cpu_present),
        .reset_n_out   (reset_n_out),
        .reset_n_oe    (reset_n_oe),
        .hlt_n_out     (hlt_n_out),
        .hlt_n_oe      (hlt_n_oe),
        .br_n_out      (br_n_out),
        .br_n_oe       (br_n_oe),
        .bg_n_out      (bg_n_out),
        .bg_n_oe       (bg_n_oe),
        .boss_n_out    (boss_n_out),
        .boss_n_oe     (boss_n_oe),
        .br_68sec000_n (BR_CPU_3V3)
    );

    // Open collector: drive low or release, never drive high.
    // RESET IS HELD WHILE THE LOADER RUNS. A 1 MB image plus its read-back is
    // about 116 ms against bus_arbiter's 150 ms window, leaving roughly 31 ms
    // -- too little to race a fixed timer. Gating here releases reset at
    // max(150 ms, loader finished) instead, and bus_arbiter is left alone.
    wire rst_n_out_eff = reset_n_out & ~ld_busy;
    wire rst_n_oe_eff  = reset_n_oe  | ld_busy;
    assign RST_3V3  = rst_n_oe_eff ? rst_n_out_eff : 1'bz;
    assign HLT_3V3  = hlt_n_oe   ? hlt_n_out   : 1'bz;
    assign BR_3V3   = br_n_oe    ? br_n_out    : 1'bz;
    assign BG_3V3   = bg_n_oe    ? bg_n_out    : 1'bz;
    assign BOSS_3V3 = boss_n_oe  ? boss_n_out  : 1'bz;

    // -----------------------------------------------------------------------
    // 6800 cycles and the E clock
    //
    // The 68SEC000 has no E, VMA or VPA pins, so this block runs the whole
    // synchronous cycle when Gary answers with VPA. It is wired in two halves:
    //
    //   NOW   E generation / phase lock / e_ready / VMA. e_ready replaces the
    //         1'b1 that bus_arbiter was given in step 1, so the arbiter now
    //         really does hold the CPU in reset until an E source exists.
    //         vma_n_oe is bus_owned, which discharges one of the three things
    //         bus_arbiter's header says main_top owes it.
    //
    //   STEP 3  cia_data / data / drive_d / ack / as_release. All of those need
    //         D[15:0], and the FPGA cannot see the data bus at all while U7 is
    //         in high-Z -- OE_D_HIGH and OE_D_LOW are still tied high below.
    //         d_in is 16'h0000 until the transceiver is under control; it
    //         captures zeros rather than garbage, and nothing reads the result
    //         because drive_d is parked. Wire d_in to the real bus and unpark
    //         the four outputs in the same change that takes over U7.
    //
    // E IS NOT DRIVEN ON JP2 ALONE. The module listens for ~144 us first and
    // only drives if nothing else is toggling E, because a socketed 68000 keeps
    // its E free-running even while arbitrated off the bus and even in reset.
    // JP2 open reads high through R26 (10k to 3V3), so no internal pull-up is
    // needed -- and MAX 10 could not supply a pull-down here anyway.
    // -----------------------------------------------------------------------
    // AS_MB AND dma_active, BOTH REGISTERED BEFORE THEY GATE ANYTHING.
    //
    // Two separate reasons, and the first is correctness, not speed:
    //
    //  * AS_MB is driven by a Zorro master on the 7 MHz grid, asynchronous to
    //    clk_sys. Every other Amiga input in this file goes through two flops
    //    -- sy_bgack, sy_bg68, sy_as_cpu, sy_vpa, sy_br, sy_bg, sy_reset. The
    //    first version of the DMA support read the pad raw, which is a
    //    metastability hazard on a signal that gates an SDRAM request.
    //
    //  * dma_active is `arbiter & arb_sane & ~bgack_q` inside bus_arbiter, so
    //    reading it combinationally put THREE ARBITER REGISTERS in the path to
    //    the SDRAM command pins: arbiter FF -> AND -> AS_MB pad -> cyc_n ->
    //    fm_space -> fm_req_now -> req -> the controller's S_IDLE decode ->
    //    RAS/CAS/WE, all inside one 5.820 ns clock. Measured at -0.951 with
    //    arb_sane -> sdram_ras_n worst and twelve of twelve paths violated,
    //    against a seed spread of 0.761 -- structural, not placement.
    //
    // The cost is two clk_sys, 11.64 ns, before a DMA cycle is recognised. The
    // master's cycle is 139.68 ns, so that is 8% of it, and the address is
    // valid before /AS falls exactly as it is for the CPU -- which is the same
    // argument that justifies owns_r being registered inside fastmem_zii.
    reg [1:0] sy_as_mb = 2'b11;
    reg       dma_active_q = 1'b0;
    always @(posedge clk_sys) begin
        sy_as_mb     <= {sy_as_mb[0], AS_MB_3V3};
        dma_active_q <= dma_active;
    end

    reg [1:0] sy_as_cpu = 2'b11, sy_vpa = 2'b11;
    always @(posedge clk_sys) begin
        sy_as_cpu <= {sy_as_cpu[0], AS_CPU_3V3};
        sy_vpa    <= {sy_vpa[0],    VPA_3V3};
    end

    wire        e_out, e_oe, vma_n_out, vma_n_oe, e_ready;
    wire        m68_as_release, m68_ack, m68_drive_d, m68_busy;
    wire [15:0] m68_data;

    m6800 u_m6800 (
        .clk         (clk_sys),
        .bus_owned   (bus_owned),
        .jp2_gen_e   (~JP2),            // closed = low = generate
        .e_in        (E_3V3),
        .e_out       (e_out),
        .e_oe        (e_oe),
        .vma_n_out   (vma_n_out),
        .vma_n_oe    (vma_n_oe),
        .as_cpu_n    (AS_CPU_3V3),      // live, for the cycle-exit path
        .as_cpu_q    (sy_as_cpu[1]),
        .vpa_q       (sy_vpa[1]),
        .rw_n        (RW_3V3),
        .d_in        (d_bus_in),
        .as_release  (m68_as_release),
        .ack         (m68_ack),
        .drive_d     (m68_drive_d),
        .data        (m68_data),
        .e_ready     (e_ready),
        .busy        (m68_busy)
    );

    assign E_3V3   = e_oe      ? e_out     : 1'bz;
    assign VMA_3V3 = vma_n_oe  ? vma_n_out : 1'bz;

    // -----------------------------------------------------------------------
    // U7 handoff
    //
    // Requests, and why each is what it is:
    //
    //   want_fpga   the 6800 replay. m6800 captured the CIA word on E's
    //               falling edge and now has to present it to our CPU, which
    //               means U7 must be OFF and we drive the local bus.
    //
    //   want_read   a 6800 READ before the replay: the Amiga's data has to
    //               reach m6800's d_in, so A->B with U7 on.
    //
    //   want_write  a 6800 WRITE. Our CPU sources the data and it has to get
    //               OUT to the CIA, so B->A. This is the one I had backwards
    //               at first: a write is not "read with the FPGA quiet", it
    //               is the opposite direction through U7.
    //
    // rw_n is used live rather than latched, matching what m6800 does with it
    // in VP_ACK. If it ever did glitch mid-cycle the handoff would bounce
    // through S_OFF and lose a cycle, which is a hang, not contention.
    // -----------------------------------------------------------------------
    wire [15:0] d_bus_in = {D15_3V3, D14_3V3, D13_3V3, D12_3V3,
                            D11_3V3, D10_3V3, D9_3V3,  D8_3V3,
                            D7_3V3,  D6_3V3,  D5_3V3,  D4_3V3,
                            D3_3V3,  D2_3V3,  D1_3V3,  D0_3V3};

    // BUG FIX, found while wiring fast RAM in. Step 3a conditioned all three
    // requests on m68_busy, so during an ORDINARY pass-through cycle -- a
    // plain read of Kickstart or chip RAM -- none of them was asserted,
    // bus_buffers resolved want to T_IDLE, and U7 was switched OFF. The CPU
    // would have read nothing at all from the motherboard. tb_bus_buffers
    // could not catch it: it proves the handoff FSM never creates contention,
    // which is true, but it never asks what main_top requests of it. Rev 2B is
    // no help either -- it had no transceiver, the Trion drove the bus
    // directly through the FETs, so U7 and its request logic are new here.
    //
    // The requests are now decoded from the ADDRESS AND DIRECTION, and are
    // deliberately NOT gated on AS. Gating on AS would return U7 to T_IDLE in
    // every gap between cycles, and the FSM spends DEAD+2 clocks on
    // T_IDLE -> T_FPGA even though U7 is off in both -- five wasted clocks on
    // every fast RAM access, against a read that takes about six.
    //
    //   want_fpga   everything WE answer, in either direction. U7 off.
    //               Fast RAM writes are in here too: our CPU sources the data
    //               and the FPGA reads the local bus directly, so U7 has
    //               nothing to do, and keeping the request steady means
    //               back-to-back fast RAM cycles never pay a turnaround.
    //   want_write  any other write. Our CPU sources it and it has to get OUT,
    //               so B->A.
    //   want_read   everything else, which is also the resting state. A->B,
    //               matching RN7's pull-up on DATA_DIR.
    //
    // iack_addr is decoded straight from the FC pins rather than from `iack`
    // below, so that this has no AS in its path either; an interrupt
    // acknowledge is answered with our own autovector, so U7 must be off from
    // the first clock of the cycle, not from when vec_d finally asserts.
    wire fm_sel_addr;                 // driven by fastmem_zii, see SDRAM below
    wire iack_addr = bus_owned & FC2_3V3 & FC1_3V3 & FC0_3V3;

    // ~bus_owned is in here so the transceiver sits OFF whenever the bus is
    // not ours -- before the arbiter runs, and throughout a DMA burst. T_FPGA
    // means "U7 off"; the FPGA cannot actually drive in that window because
    // d_bus_oe is gated on `drive`, which requires bus_owned.
    //
    // These three are one-hot by construction, which matters: bus_buffers
    // resolves a multi-hot request to T_IDLE rather than picking a winner.
    // DMA. dma_active comes from bus_arbiter; the master drives /AS on AS_MB,
    // which we have released to Hi-Z because as_mb_oe requires bus_owned.
    wire dma_cyc  = dma_active_q & ~sy_as_mb[1];
    wire dma_ours = dma_cyc & fm_sel_addr;
    wire dma_rd   = dma_ours &  RW_3V3;     // master READS our fast RAM
    wire dma_wr   = dma_ours & ~RW_3V3;     // master WRITES our fast RAM

    // THE TRANSCEIVER DIRECTION INVERTS FOR DMA, and getting this backwards
    // silently corrupts every DMA transfer rather than failing cleanly.
    //
    // DATA_DIR high is A->B, which this file's pin table calls "card not
    // driving Amiga". For the CPU, a READ brings data IN from the Amiga, so a
    // read is A->B. For a bus master the far side is the other end of the
    // transfer: the master READING our fast RAM means data must go OUT to the
    // Amiga, which is B->A -- the direction a CPU WRITE uses. So:
    //
    //   master reads  us (RW=1)  data local -> Amiga   B->A   want_write
    //   master writes us (RW=0)  data Amiga -> local   A->B   want_read
    //
    // Exactly opposite to the CPU column. Note this is not contention: on a
    // DMA read the FPGA drives the local bus while U7's B side RECEIVES, so
    // "U7 enabled" and "FPGA driving" coexist here, unlike the A->B case.
    //
    // Still one-hot in all four regimes: CPU (as before), DMA-not-ours (all
    // off), DMA read, DMA write.
    wire cpu_fpga  = m68_drive_d | iack_addr | fm_sel_addr;

    wire buf_fpga  = bus_owned ?  cpu_fpga            : ~dma_ours;
    wire buf_write = bus_owned ? (~cpu_fpga & ~RW_3V3) : dma_rd;
    wire buf_read  = bus_owned ? (~cpu_fpga &  RW_3V3) : dma_wr;
    wire fpga_drive_ok, buf_busy;

    bus_buffers #(.DEAD(3)) u_buf (
        .clk           (clk_sys),
        .want_read     (buf_read),
        .want_write    (buf_write),
        .want_fpga     (buf_fpga),
        .oe_d_high     (OE_D_HIGH),
        .oe_d_low      (OE_D_LOW),
        .data_dir      (DATA_DIR),
        .fpga_drive_ok (fpga_drive_ok),
        .busy          (buf_busy)
    );

    // The ONLY place the FPGA drives the local data bus. fpga_drive_ok is not
    // belt-and-braces: m6800 raises drive_d the instant it enters VP_ACK,
    // which is several cycles before U7 has actually let go, so without this
    // AND the two would overlap.
    // vec_d wins over m6800: an interrupt acknowledge drives the low byte with
    // the autovector and nothing else is in flight during one.
    // Every FPGA-sourced read now waits on fpga_drive_ok, the autovector
    // included. In 3b-i vec_d did not: iack only turned U7 off once vec_d
    // asserted, so the two could overlap. buf_fpga now requests T_FPGA from
    // the first clock of the cycle instead, which makes the gate meaningful.
    // The autoconfig nibble sits on D15:12 and so needs /UDS, hence the lanes
    // term rather than a bare 16'hF000.
    wire fm_rd = fm_space & RW_3V3;

    // `drive` is CPU-only (it requires bus_owned), which is right for the
    // autovector, the 6800 replay and autoconfig -- all CPU cycles. The fast
    // RAM read path is the one case that must also drive during DMA.
    wire drive_dma = dma_rd & (~UDS_3V3 | ~LDS_3V3);
    wire drive_fm  = drive | drive_dma;

    wire [15:0] d_bus_out = vec_d    ? {8'h00, avec}
                          : fm_ac_oe ? {fm_ac_dout, 12'h000}
                          : fm_space ? fm_dout
                          :            m68_data;
    wire [15:0] d_bus_oe  = vec_d       & drive & fpga_drive_ok ? 16'h00FF
                          : fm_ac_oe    & drive & fpga_drive_ok ? (16'hF000 & lanes)
                          : fm_rd    & drive_fm & fpga_drive_ok ? lanes
                          : m68_drive_d & drive & fpga_drive_ok ? lanes
                          :                                       16'h0000;

    assign D0_3V3  = d_bus_oe[0] ? d_bus_out[0]  : 1'bz;
    assign D1_3V3  = d_bus_oe[1] ? d_bus_out[1]  : 1'bz;
    assign D2_3V3  = d_bus_oe[2] ? d_bus_out[2]  : 1'bz;
    assign D3_3V3  = d_bus_oe[3] ? d_bus_out[3]  : 1'bz;
    assign D4_3V3  = d_bus_oe[4] ? d_bus_out[4]  : 1'bz;
    assign D5_3V3  = d_bus_oe[5] ? d_bus_out[5]  : 1'bz;
    assign D6_3V3  = d_bus_oe[6] ? d_bus_out[6]  : 1'bz;
    assign D7_3V3  = d_bus_oe[7] ? d_bus_out[7]  : 1'bz;
    assign D8_3V3  = d_bus_oe[8] ? d_bus_out[8]  : 1'bz;
    assign D9_3V3  = d_bus_oe[9] ? d_bus_out[9]  : 1'bz;
    assign D10_3V3 = d_bus_oe[10] ? d_bus_out[10] : 1'bz;
    assign D11_3V3 = d_bus_oe[11] ? d_bus_out[11] : 1'bz;
    assign D12_3V3 = d_bus_oe[12] ? d_bus_out[12] : 1'bz;
    assign D13_3V3 = d_bus_oe[13] ? d_bus_out[13] : 1'bz;
    assign D14_3V3 = d_bus_oe[14] ? d_bus_out[14] : 1'bz;
    assign D15_3V3 = d_bus_oe[15] ? d_bus_out[15] : 1'bz;

    // -----------------------------------------------------------------------
    // Cycle pass-through and interrupt acknowledge
    //
    // Ported from T8Q144-dev, which is the tested rev 2B firmware. Adapted
    // only where rev 3A differs: the Trion needs split IN/OUT/OE ports for
    // every tri-state, MAX 10 has real inouts, so those collapse into `? :`.
    //
    // NOTE there is deliberately no turbo mode here. T8Q144-dev's own header
    // says "STILL MISSING: maprom, clockport, turbo" and it parks JP1, so the
    // registered AS/DTACK variants belong to a feature that has not been
    // built yet. JP1 stays parked here too.
    // -----------------------------------------------------------------------
    wire [2:0] fc      = {FC2_3V3, FC1_3V3, FC0_3V3};
    wire       cpu_as  = ~AS_CPU_3V3;
    wire       iack    = cpu_as & (fc == 3'b111) & bus_owned;

    // Only the addressed lane. A cycle with neither strobe transfers nothing,
    // so not driving it is correct by definition rather than merely safe.
    wire [15:0] lanes = {{8{~UDS_3V3}}, {8{~LDS_3V3}}};
    wire        drive = cpu_as & bus_owned & (~UDS_3V3 | ~LDS_3V3);

    // AVEC is strapped high through RN5 and cannot be driven, so the only way
    // to end an interrupt acknowledge is DTACK plus a vector byte. AS is never
    // forwarded for one: Gary decodes $FFFFFx as ROM and would drive the same
    // data bus we are.
    wire [7:0] avec = 8'd24 + {5'd0, A3_3V3, A2_3V3, A1_3V3};   // 25..31

    reg       vec_d    = 1'b0;
    reg       iack_ack = 1'b0;
    reg [1:0] iack_dly = 2'd0;
    always @(posedge clk_sys) begin
        if (!bus_owned || AS_CPU_3V3) begin
            vec_d    <= 1'b0;
            iack_ack <= 1'b0;
            iack_dly <= 2'd0;
        end else if (!sy_as_cpu[1] && fc == 3'b111) begin
            if (iack_dly == 2'd1) begin         // one clock for the bus to clear
                vec_d    <= 1'b1;
                iack_ack <= 1'b1;
            end else
                iack_dly <= iack_dly + 2'd1;
        end
    end

    // AS is withheld for anything we answer ourselves; Gary qualifies every
    // decode on AS, so this is what keeps the motherboard out of the cycle.
    // The OR terms are decoded from the ADDRESS ONLY and are NOT qualified
    // with AS: AS_CPU already forces this high when no cycle is running, so
    // adding AS changes nothing logically but drags the path through the whole
    // address comparator -- in the rev 2B firmware that alone cost 2.9 -> 11.2 ns.
    // iack_addr is defined up in the U7 section, straight off the FC pins, so
    // the transceiver request and this share one address-only decode.
    // fm_sel_addr covers the fast RAM window AND the autoconfig space, and is
    // likewise address-only -- which is what this comment is asking for.
    wire as_mb_out   = AS_CPU_3V3 | iack_addr | m68_as_release | fm_sel_addr;

    // Released as soon as our own CPU grants the bus, NOT when we get around
    // to observing BGACK. sy_bgack is two clocks of synchroniser behind the
    // pin and a master can drive AS the moment it asserts BGACK, so keying
    // this off bus_owned ALONE -- which is what I wrote first -- leaves us
    // driving AS_MB against the master for ~280 ns at the start of every DMA
    // burst. BG_CPU_3V3 is used raw and falls before BGACK, which closes the
    // window; the cpu_as term keeps us driving if a cycle of ours is still in
    // flight.
    wire as_mb_oe    = bus_owned & (BG_CPU_3V3 | cpu_as);
    assign AS_MB_3V3 = as_mb_oe ? as_mb_out : 1'bz;

    // Gary answers a 6800 cycle with VPA and never with DTACK, so forwarding
    // is safe until we know which it is. Local acks are qualified with live AS
    // so one cannot leak into the following cycle. This is the third of the
    // three things bus_arbiter's header asked for: fwd_dtack drops with
    // bus_owned, so DTACK stops being forwarded when we lose the bus.
    // Fast RAM and autoconfig answer locally, so DTACK must stop being
    // forwarded for those cycles as well. fm_dtack_n and fm_ac_dtack_n are
    // each self-qualified inside fastmem_zii -- fm_dtack_n only asserts from
    // its own B_REQ or fm_hold, fm_ac_dtack_n only during an autoconfig
    // access -- so they can be ORed in directly.
    //
    // fm_ready is the same lesson as m68_data_ready: only a cycle where WE
    // source the data has to wait for the U7 handoff. A fast RAM or
    // autoconfig WRITE needs no data from us, and gating it on fpga_drive_ok
    // would hang the CPU on every one of them.
    wire fm_drives = fm_rd | fm_ac_oe;
    wire fm_ready  = fm_drives ? fpga_drive_ok : 1'b1;
    wire fm_ack    = (~fm_dtack_n | ~fm_ac_dtack_n) & fm_ready;

    wire loc_ack   = (iack_ack & fpga_drive_ok) | (m68_ack & m68_data_ready)
                   | fm_ack;
    wire fwd_dtack = bus_owned & ~iack & ~m68_busy & ~fm_sel_addr;

    // A 6800 WRITE needs no data from us, so only a READ waits for the U7
    // handoff. Gating on fpga_drive_ok alone -- which is what I suggested in
    // step 3a -- hangs the CPU on every 6800 write, because drive_d is 0 there
    // and fpga_drive_ok therefore never rises.
    wire m68_data_ready = m68_drive_d ? fpga_drive_ok : 1'b1;

    assign DTACK_CPU_3V3 = (fwd_dtack ? DTACK_MB_3V3 : 1'b1) & ~(loc_ack & cpu_as);

    // ANSWERING A ZORRO MASTER whose DMA lands in our fast RAM.
    //
    // OPEN COLLECTOR, NOT A DRIVER. /DTACK on the Amiga is wired-OR with a
    // pull-up: Gary and every expansion board pull it low and release it, and
    // two of them driving opposite levels is a short. U6 channel 2's /OE is
    // strapped to GND, so this ball has NO isolation from the backplane at any
    // time -- not during DMA, not during reset, not before configuration. So
    // the only legal states are 0 and Hi-Z. Never 1. Rev 2B drove it the same
    // way, with a constant 0 output and the OE carrying all the information.
    //
    // bus_owned is not in the condition because dma_cyc already implies it is
    // not our bus: dma_active comes from the arbiter having seen BGACK, and
    // AS_MB is released to Hi-Z whenever bus_owned is low, which is what lets
    // us read the master's /AS off it in the first place.
    assign DTACK_MB_3V3 = (dma_cyc & fm_ack_dma) ? 1'b0 : 1'bz;

    // Address/control FETs. RN7 pulls this up, so the board rests isolated and
    // closes only once the arbiter is running. Left closed during DMA on
    // purpose: it is how the FPGA snoops a master's address for fast RAM.
    assign OE_ABUS = ~running;

    // -----------------------------------------------------------------------
    // SDRAM
    // -----------------------------------------------------------------------
    wire        sd_ready, sd_ack;
    wire [15:0] sd_rdata;
    wire        b_req, b_we, b_wr_valid;
    wire [23:0] b_addr;
    wire [15:0] b_wdata;
    wire [1:0]  b_byte_en;

    // -----------------------------------------------------------------------
    // Zorro II autoconfig fast RAM
    //
    // Ported from base64_gateware; see fastmem_zii.v's header for what changed
    // and why. The SDRAM handshake is interface-identical, so this is a
    // wire-up. ack_early/rdata_live were left open before this step and are
    // connected now -- they are what makes the read zero-wait-state.
    // -----------------------------------------------------------------------
    wire [23:1] a_bus = {A23_3V3, A22_3V3, A21_3V3, A20_3V3, A19_3V3, A18_3V3,
                         A17_3V3, A16_3V3, A15_3V3, A14_3V3, A13_3V3, A12_3V3,
                         A11_3V3, A10_3V3, A9_3V3,  A8_3V3,  A7_3V3,  A6_3V3,
                         A5_3V3,  A4_3V3,  A3_3V3,  A2_3V3,  A1_3V3};

    // ---- mapROM control, now entirely in hardware -------------------------
    // THERE IS NO CONTROL REGISTER AND NO CLI TOOL. JP3 decides whether the
    // loader runs at all, and the loader's own verified result decides whether
    // the shadow answers. Open JP3, reboot, and mapROM is simply not applied --
    // which is all the register's one remaining bit was for. fastmem_zii is
    // now the only board in the chain, so its CFGOUT goes straight to the pin.
    //
    // ld_done and ld_ok are LATCHING outputs: they go high together in the
    // loader's S_FINISH and stay there until reset. This is a level that holds
    // for the power cycle, not a pulse that needed a flop behind it -- which is
    // why dropping the register costs nothing here.
    wire maprom_active = ld_done & ld_ok;

    // PERMANENT WRITE PROTECT. maprom_load was the Amiga-side write enable for
    // the shadow, for the software mapROM path that copied the motherboard ROM
    // in through the $F80000 window. The loader has never needed it: it writes
    // the shadow through the pre-boot port into sdram_ctrl, not through
    // fastmem's mr_space. Tied low the shadow ignores Amiga writes exactly like
    // real ROM (fastmem_zii.v:377), and no stray write can unprotect it.
    //
    // It also shortens the path it feeds:
    //     mr_space = mr_win_r && ((rw & maprom_active) | (~rw & maprom_load))
    // folds to mr_win_r && rw && maprom_active -- three inputs where there were
    // four, on the compare that feeds fastmem's window decode.
    wire maprom_load = 1'b0;

    // ---- U9 boot ROM loader ------------------------------------------------
    wire        spi_sel_flash, spi_tx_start, spi_rx_valid, spi_busy;
    wire [7:0]  spi_tx_byte, spi_rx_byte, spi_clk_div;
    wire        spi_sclk, spi_mosi, spi_ss_flash_n, spi_bus_oe;
    wire        ld_req, ld_we, ld_wr_valid, ld_busy, ld_done, ld_ok;
    wire [23:0] ld_addr;
    wire [15:0] ld_wdata;
    wire [1:0]  ld_byte_en;
    wire [2:0]  ld_fail_code;

    // One-shot from the loader's success, so it SETS mr_ctrl[1] rather than
    // holding it. A level would pin mapROM on for ever and the maprom CLI
    // tool could never turn it off before a reflash.
    // (ld_set_active and its edge detector went with the control register: a
    // register needed a one-clock SET so software could clear it afterwards,
    // and nothing can write it now. maprom_active is the level, declared above.)

    wire        fm_space, fm_dtack_n, fm_ack_dma;
    wire [15:0] fm_dout;
    wire        fm_ac_access, fm_ac_oe, fm_ac_dtack_n;
    wire [3:0]  fm_ac_dout;
    wire        fm_req, fm_we, fm_wr_valid;
    wire [23:0] fm_addr;
    wire [15:0] fm_wdata;
    wire [1:0]  fm_byte_en;

    fastmem_zii #(
        .MFG_ID  (16'h144A),
        .PROD_ID (8'd14),
        .SERIAL  (32'd0)
    ) u_fastmem (
        .clk          (clk_sys),
        .reset        (sys_reset),
        // The Amiga reset line, for OVL only. sys_reset follows !pll_locked
        // and so never fires on a warm reset; the overlay has to come back on
        // every reset or the next SP/PC fetch misses the shadow.
        .rst_amiga    (~sy_reset[1]),
        .ramsz_n      ({RAMSZ3, RAMSZ2, RAMSZ1, RAMSZ0}),

        .cfgin_n      (CFGIN_3V3),
        .as_n         (AS_CPU_3V3),
        .dma_n        (~dma_cyc),
        .uds_n        (UDS_3V3),
        .lds_n        (LDS_3V3),
        .rw           (RW_3V3),
        .a            (a_bus),
        .d_in         (d_bus_in),

        .fm_sel_addr  (fm_sel_addr),
        .fm_space     (fm_space),
        .fm_ack_dma   (fm_ack_dma),
        .fm_dout      (fm_dout),
        .fm_dtack_n   (fm_dtack_n),
        .cfgout_n     (CFGOUT_3V3),    // sole board: straight to the pin

        .fm_ac_access (fm_ac_access),
        .fm_ac_dout   (fm_ac_dout),
        .fm_ac_oe     (fm_ac_oe),
        .fm_ac_dtack_n(fm_ac_dtack_n),

        .req          (fm_req),
        .we           (fm_we),
        .saddr        (fm_addr),
        .wdata        (fm_wdata),
        .byte_en      (fm_byte_en),
        .wr_valid     (fm_wr_valid),
        .ack          (sd_ack),
        .rdata        (sd_rdata),
        .sdram_ready  (sd_ready),

        // Both tied in hardware now -- see the note above their declarations.
        // maprom_active is the loader's verified result; maprom_load is 0, so
        // the shadow is write-protected from the Amiga side for good.
        .maprom_load  (maprom_load),
        .maprom_active(maprom_active)
    );

    // -----------------------------------------------------------------------
    // -----------------------------------------------------------------------
    // Who owns the SDRAM port
    //
    // sdram_bist sweeps the whole device at power-up and is the only bring-up
    // diagnostic for the memory, so it keeps the port until it finishes. With
    // SWEEP_BITS=16 that is 64K words, about 3 ms, against the arbiter's 150 ms
    // reset hold -- so in practice fast RAM cannot collide with it. The mux is
    // here anyway rather than relying on that: the BIST is scaffolding and the
    // timing of its departure should not be a correctness argument.
    // -----------------------------------------------------------------------
    wire        bist_req, bist_we, bist_wr_valid;
    wire [23:0] bist_addr;
    wire [15:0] bist_wdata;
    wire [1:0]  bist_byte_en;

    // b_req IS AN OR, NOT A MUX -- the other five stay muxes. The request is
    // the only one of the six where both sources are provably zero outside
    // their own window, and it is the one on the critical path: at seed 7 the
    // worst path was bstate.B_REQ -> b_req~0 -> b_req~1 -> always5~0 ->
    // Selector43~2 -> Selector33~3 -> sdram_we_n, five levels with 1.70 ns
    // spent in b_req alone. Dropping the mux stage removes one of the five.
    //
    // WHY IT IS SAFE, both directions:
    //   * bist_req is cleared when the sweep ends (sdram_bist line 119) and is
    //     low from then until the next power cycle.
    //   * fastmem cannot request before the sweep finishes. fm_req_now needs
    //     fm_space, which needs owns_r -- which needs `configured`, which needs
    //     Kickstart to have run autoconfig. bus_arbiter holds the Amiga in
    //     reset for 150 ms; the sweep takes about 3 ms. The CPU is not even
    //     fetching yet. The DMA branch needs dma_active_q, which needs the
    //     arbiter to have granted the bus, which likewise cannot happen during
    //     the reset hold. So bstate never leaves B_IDLE before bist_done.
    //
    // This is the same ordering argument as the bist_done multicycle in
    // SF2000.sdc, and it goes away with sdram_bist after bring-up.
    //
    // b_we DELIBERATELY STAYS A MUX: fastmem drives `we = ~rw`, which is high
    // whenever the bus is doing a write, requested or not, so an OR there
    // would corrupt BIST writes. Same for wdata/byte_en/addr -- sdram_bist
    // holds its last swept address rather than clearing it.
    spi_port u_spi (
        .clk(clk_sys), .reset(sys_reset),
        .clk_div(spi_clk_div),
        .sel_flash(spi_sel_flash), .sel_rp(1'b0),
        .tx_byte(spi_tx_byte), .tx_start(spi_tx_start),
        .rx_byte(spi_rx_byte), .rx_valid(spi_rx_valid), .busy(spi_busy),
        .sclk(spi_sclk), .mosi(spi_mosi), .miso(MISO),
        .ss_flash_n(spi_ss_flash_n), .ss_rp_n(SS_RP2354),
        .prog_det(PROG_DET), .bus_oe(spi_bus_oe)
    );

    // Released to an external programmer when PROG_DET is high. SS_RP2354 is
    // driven by spi_port directly and is deliberately NOT in this list.
    assign SCLK      = spi_bus_oe ? spi_sclk       : 1'bz;
    assign MOSI      = spi_bus_oe ? spi_mosi       : 1'bz;
    assign SS_W25Q16 = spi_bus_oe ? spi_ss_flash_n : 1'bz;

    // THE clk_cap -> clk_sys CROSSING, owned here rather than inside the
    // loader. sdram_ctrl captures rdata on clk_cap (240 deg), so a clk_sys flop
    // fed from it has a 1.94 ns window, not a period. Inside rom_loader the
    // equivalent flop was dragged toward run_sum and word32 -- rdata at X3_Y0,
    // the flop at X7_Y3, 1.008 ns of route, -0.147 ns.
    //
    // TWO STAGES, and the second one is the whole point.
    //
    // This started as a single flop here, with a comment claiming that "one
    // input and one output" left nothing to compete for its placement. That was
    // WRONG, and the OVL build proved it: rdata[1] at X6_Y0, the flop at
    // X10_Y4, 1.008 ns of route, -0.111 ns -- the worst path in the design. One
    // input and one output is not the same as one CONSTRAINT. The output feeds
    // rom_loader's word32/run_sum adder, which is nowhere near the DQ pads, so
    // the fitter still had to split the difference between sitting at the pads
    // (needed for the 1.94 ns hop) and sitting by the adder (needed for nothing
    // in particular, but it pulls all the same). It compromised, and the only
    // hop that could not afford a compromise is the one that lost.
    //
    // Splitting the register gives each flop ONE job:
    //
    //   sd_rdata_cap  fed by rdata, loaded ONLY by sd_rdata_q. Its one timed
    //                 path is the 1.94 ns crossing, so the fitter is free to
    //                 put it hard against the DQ pads -- the long haul out of
    //                 it is clk_sys to clk_sys with a full 5.820 ns period and
    //                 does not care where it sits.
    //   sd_rdata_q    fed by sd_rdata_cap, read by the loader. Free to sit
    //                 beside run_sum, because its input hop has a period.
    //
    // STAGE 1 IS GATED BY REGISTERED ack, AND THAT IS WHAT MAKES THE SDC
    // EXCEPTION HONEST. An earlier version of this comment said both stages
    // were unconditional on purpose, because "an enable would put a mux in
    // front of the flop, which is what sdram_ctrl.v:268 warns about for rdata
    // itself." That was a misreading. sdram_ctrl.v:268 is about RDATA, the PAD
    // register, where a mux in the data path really would eat the external DQ
    // budget. sd_rdata_cap is an ordinary internal flop: an enable lands on its
    // `ena` port, not in the data path, and costs it nothing.
    //
    // Gated, this crossing gets exactly the property SF2000.sdc already relies
    // on for fastmem's fm_dout_r, which has the SAME source and the SAME phase
    // and does not violate. Quoting that block: the valid word is captured at
    // 3880 ps of the S_RD_DONE cycle, ack is high through the FOLLOWING cycle,
    // and a consumer that latches on registered ack latches at the END of that
    // following cycle -- 11640 ps. The window is 11640 - 3880 = 7760 ps, not
    // 1940. ack here is sdram_ctrl's registered `ack` output; ack_early is left
    // unconnected, which is the precondition that block states.
    //
    // THIS IS NOT THE EXCEPTION I RETRACTED EARLIER. That one was rdata -> a
    // flop inside rom_loader, and it was a lie because rdata is an
    // UNCONDITIONAL pad register overwritten on every clk_cap edge, so the
    // value did not survive the period the exception promised. Nothing about
    // rdata has changed. What changed is the CONSUMER: an ack-gated flop does
    // not latch on the next clk_sys edge at all, so the two-period
    // relationship is a fact about when it latches, not a promise about how
    // long rdata holds.
    //
    // Stage 2 stays unconditional: its input hop has a full period, and
    // sd_rdata_cap holds between acks, so sd_rdata_q holds too.
    //
    // Cost: one extra cycle of latency into the loader, absorbed by S_VF_DLY --
    // 256K words x 1 clk_sys is 1.5 ms, once, while the Amiga is still held in
    // reset. Nothing in the design can observe it.
    reg [15:0] sd_rdata_cap = 16'h0000;
    reg [15:0] sd_rdata_q   = 16'h0000;
    always @(posedge clk_sys) begin
        if (sd_ack) sd_rdata_cap <= sd_rdata;  // 7760 ps, gated, at the pads
        sd_rdata_q <= sd_rdata_cap;            // full period, anywhere it likes
    end

    rom_loader u_loader (
        .clk(clk_sys), .reset(sys_reset),
        .enable(~JP3),                    // R27 pulls up; fitted = low = on
        .sdram_ready(sd_ready), .prog_det(PROG_DET),
        .spi_sel_flash(spi_sel_flash), .spi_tx_byte(spi_tx_byte),
        .spi_tx_start(spi_tx_start), .spi_rx_byte(spi_rx_byte),
        .spi_rx_valid(spi_rx_valid), .spi_busy(spi_busy),
        .spi_clk_div(spi_clk_div),
        .sd_req(ld_req), .sd_we(ld_we), .sd_wr_valid(ld_wr_valid),
        .sd_addr(ld_addr), .sd_wdata(ld_wdata), .sd_byte_en(ld_byte_en),
        .sd_ack(sd_ack), .sd_rdata_q (sd_rdata_q),
        .ld_busy(ld_busy), .ld_done(ld_done), .ld_ok(ld_ok),
        .ld_fail_code(ld_fail_code)
    );

    // THE LOADER IS A THIRD REQUESTER, and b_req stays an OR for the same
    // reason it already was: the three are mutually exclusive in TIME, not by
    // construction. sdram_bist finishes before sd_ready, the loader runs from
    // sd_ready until ld_busy drops, and fastmem cannot request until
    // `configured`, which needs Kickstart to have run autoconfig -- and the
    // loader holds the Amiga in reset until it is done. The five data-side
    // muxes gain ld_busy as a top-level selector, which costs one level on
    // paths that had +6.023 ns (reads) and +2.889 ns (writes) of margin.
    // ---- PRE-BOOT PORT: sdram_bist and rom_loader merge BEHIND A REGISTER
    //
    // The first version made the loader a third input to each data mux, so
    // b_addr became a 3-to-1. On a four-input LCCOMB that is irreducibly TWO
    // levels, and it cost 0.357 ns on fastmem|saddr_r[9] -> sdram_ctrl|hit
    // (the row compare, already the 8th-worst path at +0.526) plus 0.260 ns on
    // ld_busy -> hit, because the selector sits on the same path.
    //
    // Merging the two pre-boot requesters FIRST and registering the result
    // puts fastmem's mux back to 2-to-1 with a registered select -- three
    // inputs, one LUT, exactly the depth it had when the design closed at
    // +0.344. The extra clock lands on BIST and the loader, which are a
    // 3 ms sweep and a 50-100 ms copy; neither can tell.
    //
    // preboot_q is registered as well, so ld_busy and bist_done leave the
    // fastmem path entirely rather than being its mux select.
    //
    // req is registered WITH the data. Leaving it combinational while the
    // address was a clock behind would let sdram_ctrl latch a request against
    // a stale address. Holding req one clock past its drop is harmless --
    // S_ACK_WAIT already waits for !req before returning to S_IDLE.
    reg        pre_req_q   = 1'b0;
    reg        pre_we_q    = 1'b0;
    reg        pre_wv_q    = 1'b0;
    reg [23:0] pre_addr_q  = 24'd0;
    reg [15:0] pre_wdata_q = 16'd0;
    reg [1:0]  pre_be_q    = 2'b11;
    // preboot_q is DUPLICATED, and the duplicates are preserved.
    //
    // One copy drove all 44 loads -- the 24 address-mux LUTs plus we, wr_valid,
    // wdata and byte_en -- and the OVL build put it at X12_Y6 with 0.491 ns of
    // route just to reach b_addr[9], ahead of six logic levels into
    // sdram_ctrl's hit (-0.077 ns). A high-fanout flop cannot be near all of
    // its loads, and the address mux is the one load that feeds a six-level
    // cone, so it is the one that needs the flop next to it.
    //
    // Splitting by destination lets the fitter place each copy beside its own
    // cone. They are written from the same expression on the same edge, so they
    // are the same signal by construction; `preserve` is what stops synthesis
    // helpfully merging them back into the single flop this is fixing.
    reg        preboot_q   = 1'b1  /* synthesis preserve */;  // addr mux only
    reg        preboot_d_q = 1'b1  /* synthesis preserve */;  // we/wv/wdata/be

    always @(posedge clk_sys) begin
        pre_req_q   <= ld_busy ? ld_req      : bist_req;
        pre_we_q    <= ld_busy ? ld_we       : bist_we;
        pre_wv_q    <= ld_busy ? ld_wr_valid : bist_wr_valid;
        pre_addr_q  <= ld_busy ? ld_addr     : bist_addr;
        pre_wdata_q <= ld_busy ? ld_wdata    : bist_wdata;
        pre_be_q    <= ld_busy ? ld_byte_en  : bist_byte_en;
        preboot_q   <= ~bist_done | ld_busy;
        preboot_d_q <= ~bist_done | ld_busy;
    end

    assign b_req      = pre_req_q | fm_req;
    assign b_we       = preboot_d_q ? pre_we_q    : fm_we;
    assign b_wr_valid = preboot_d_q ? pre_wv_q    : fm_wr_valid;
    assign b_addr     = preboot_q ? pre_addr_q  : fm_addr;
    assign b_wdata    = preboot_d_q ? pre_wdata_q : fm_wdata;
    assign b_byte_en  = preboot_d_q ? pre_be_q    : fm_byte_en;

    sdram_ctrl #(
        .CLK_HZ   (170_250_960),  // PAL. NTSC is 171_818_182; only T_INIT_US
                                  // and the refresh divider care, and both
                                  // have slack either way. Note this now sizes
                                  // init_cnt via $clog2 -- a stale value here
                                  // no longer silently truncates the 100 us
                                  // power-up wait, it just mis-sizes it.
        .ROW_BITS (12)            // IS42S16800J-5: 2M x16 x4, rows A0-A11
    ) u_sdram (
        .clk        (clk_sys),
        .clk_cap    (clk_cap),    // read capture, +237.86 deg; see sdram_ctrl.v
        .reset      (sys_reset),

        .req        (b_req),
        .we         (b_we),
        .wr_valid   (b_wr_valid),
        .addr       (b_addr),
        .wdata      (b_wdata),
        .byte_en    (b_byte_en),
        .ack        (sd_ack),
        // Left open ON PURPOSE. rdata_live is the raw DQ pads; see the note in
        // fastmem_zii.v. Nothing in this design may reach DQ except the
        // controller's own clk_cap capture register.
        .ack_early  (),
        .rdata      (sd_rdata),
        .rdata_live (),
        .ready      (sd_ready),

        .sdram_a    ({sdram_a12_nc, A11_SDRAM, A10_SDRAM, A9_SDRAM, A8_SDRAM,
                      A7_SDRAM,  A6_SDRAM,  A5_SDRAM,  A4_SDRAM, A3_SDRAM,
                      A2_SDRAM,  A1_SDRAM,  A0_SDRAM}),
        .sdram_ba   ({BA1_SDRAM, BA0_SDRAM}),
        // A concatenation is a legal connection to an inout port and keeps the
        // tristate where it belongs, inside the controller.
        .sdram_dq   ({DQ15, DQ14, DQ13, DQ12, DQ11, DQ10, DQ9, DQ8,
                      DQ7,  DQ6,  DQ5,  DQ4,  DQ3,  DQ2,  DQ1, DQ0}),
        .sdram_dqm  ({UDQM_SDRAM, LDQM_SDRAM}),
        // Left open on purpose: the controller's sdram_clk is just clk, and
        // this board wants a phase-shifted copy from the PLL. Driven below.
        .sdram_clk  (),
        .sdram_cke  (CKE_SDRAM),
        .sdram_cs_n (CS_SDRAM),
        .sdram_ras_n(RAS_SDRAM),
        .sdram_cas_n(CAS_SDRAM),
        .sdram_we_n (WE_SDRAM)
    );

    // See the header. Straight from PLL c0 at +218.57 deg -- no inversion here,
    // and nothing in the fabric on this path, which is what lets the Fitter
    // keep the pin on the dedicated PLL1E0 output.
    assign CLK_SDRAM = clk_sdram_ps;

    // -----------------------------------------------------------------------
    // Self test
    // -----------------------------------------------------------------------
    wire        bist_running, bist_done, bist_failed;
    wire [23:0] bist_fail_addr;
    wire [15:0] bist_fail_got, bist_fail_want;

    sdram_bist #(
        .SWEEP_BITS (16)
    ) u_bist (
        .clk       (clk_sys),
        .reset     (sys_reset),
        .ready     (sd_ready),
        .req       (bist_req),
        .we        (bist_we),
        .wr_valid  (bist_wr_valid),
        .addr      (bist_addr),
        .wdata     (bist_wdata),
        .byte_en   (bist_byte_en),
        .ack       (sd_ack),
        .rdata     (sd_rdata),
        .running   (bist_running),
        .done      (bist_done),
        .failed    (bist_failed),
        .fail_addr (bist_fail_addr),
        .fail_got  (bist_fail_got),
        .fail_want (bist_fail_want)
    );

    // -----------------------------------------------------------------------
    // Safe idle
    // -----------------------------------------------------------------------
    // OE_D_HIGH / OE_D_LOW / DATA_DIR are driven by bus_buffers now.

    assign CP_BUF_OE = 1'b1;   // both clockport transceivers in high-Z
    assign CP_D_DIR  = 1'b0;   // B -> A, FPGA off the header's data bus
    assign CP_RESET  = 1'b0;   // U18 pulls J12 pin 40 low, device held in reset

    // -----------------------------------------------------------------------
    // LED
    //
    // 85.1255 MHz / 2^26 = 1.27 Hz; / 2^24 = 5.1 Hz; / 2^23 = 10.1 Hz. SD_CS is
    // active low and U12 inverts it, so the LED is lit while SD_CS is low.
    //
    // SD_CS is also the card's DAT3/CS line. Toggling it is harmless here: no
    // clock is driven on SD_CLK, so the card sees no transaction.
    // -----------------------------------------------------------------------
    reg [25:0] tick = 26'd0;
    always @(posedge clk_sys)
        tick <= tick + 26'd1;

    assign SD_CS = !pll_locked   ? 1'b1                      // dark
                 : !grid_locked  ? ~tick[22]                 // fast flutter
                 : !sd_ready     ? ~tick[24]                 // medium blink
                 : bist_failed   ? ~(tick[22] & tick[24])    // stutter
                 : bist_done     ? 1'b0                      // solid lit
                                 : ~tick[25];                // slow blink

    // fail_addr/fail_got/fail_want have no reader, so Quartus WILL strip them
    // and report them as removed registers. That is expected and harmless: the
    // failed flag itself drives the LED, so the comparator that sets it is kept
    // and the test still detects a bad word -- you just lose the detail of
    // which one. To recover it, tap them with Signal Tap or In-System Sources
    // and Probes, which gives them a reader and brings them back.
    //
    // Do not try to keep them with a dangling wire: an unread wire is removed
    // along with everything feeding it, so it buys nothing in Quartus. The
    // reference below exists only to keep Verilator's lint quiet.
    //
    // verilator lint_off UNUSED
    // A12 is not routed: the 128 Mb part has 12 row bits and a 68000 cannot
    // address a larger one. sdram_a[12] therefore goes nowhere.
    wire sdram_a12_nc;

    // bus_arbiter's status outputs have no consumer yet. bus_owned is the one
    // that matters: its header says main_top must gate DTACK forwarding on it
    // and tri-state AS_MB and VMA when it drops. None of those exist until the
    // bus interface lands, so it is parked here -- milestone 3 step 3.
    wire _unused = &{1'b0, sdram_a12_nc, bist_running, bist_fail_addr, bist_fail_got,
                     // IRQ_RP2354 (D13) is parked until the RP2354A link
                     // exists; declared so the pin assignment is not ignored.
                     IRQ_RP2354,
                     // ld_fail_code says WHY the loader gave up: 1 magic
                     // (a blank U9 reads FF), 2 length, 3 stream checksum,
                     // 4 read-back through the shadow, 5 programmer attached.
                     // Nothing reads it yet, and with the register window gone
                     // there is nowhere for it to be read FROM: it wants a JTAG
                     // probe during bring-up, or whatever register block
                     // sfflash eventually needs for the SPI port.
                     ld_fail_code,
                     bist_fail_want, phase, phase_zero,
    //
    // m68_ack was unparked in 3b-i and is gated there, as the note that used
    // to sit here required: loc_ack takes (m68_ack & m68_data_ready), because
    // m6800 raises ack in the same cycle as drive_d, which is BEFORE
    // fpga_drive_ok, and forwarding it raw would tell our CPU the data is
    // ready while U7 still owned the bus.
    //
    // fm_ac_access is the autoconfig cycle flag. fm_ac_oe and fm_ac_dtack_n
    // carry everything main_top actually needs, and fm_sel_addr already
    // covers the $E8xxxx decode for AS_MB and the U7 request, so this is
    // parked rather than wired.
                     dma_capable, took_bus, running,
                     arb_sane, relayed, master_took, cpu_present,
                     buf_busy, JP1, fm_ac_access};
    // verilator lint_on UNUSED

endmodule

`default_nettype wire
