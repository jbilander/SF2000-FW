// ============================================================================
// clockport.v  --  Spitfire 2000: A1200-style clockport on J12
//
// Sixteen byte-wide registers at odd addresses four bytes apart, the usual
// $D80001, $D80005, $D80009 ... layout. A2-A5 run from the connector straight
// to the card and select the register; A1 is not wired, so $D80001 and
// $D80003 alias exactly as they do on a real A1200.
//
// DATA NEVER TOUCHES THE FPGA. J12 pins 31-38 are D7-D0 on the shared bus, so
// on a write the CPU drives the card directly and on a read the card drives
// the CPU. All we do is decode, drive three control lines, and answer DTACK.
//
// POLARITY, VIA U12 (74AHCT14, hex Schmitt INVERTER):
//   CS   FPGA -> U12.9 -> U12.8 -> U12.1 -> U12.2 -> J12.22.  Two inversions,
//        so the pin carries the connector's level: drive LOW to assert.
//   IORD FPGA -> U12.3 -> U12.4 -> J12.25.  One inversion, so drive HIGH to
//   IOWR FPGA -> U12.5 -> U12.6 -> J12.26.  assert /IORD or /IOWR.
//
// That asymmetry is the trap here, so the ports are named for what the FPGA
// pin does, not for what arrives at the card.
//
// CP_RTC_CS and CP_RTC_DS go only to pull-ups on RN6; the FPGA cannot drive
// them, so a card needing those two will not work on this board.
//
// TIMING. Clockport peripherals are slow and the spec gives them a leisurely
// cycle, so the strobe is held for CP_WAIT clocks before we acknowledge.
// Four clocks is 564 ns at 7 MHz, which is comfortable for anything that
// calls itself a clockport device and costs nothing -- these are register
// pokes, not a data path.
// ============================================================================

`default_nettype none

module clockport #(
    parameter [7:0]   BASE    = 8'hD8,  // $D80001, the customary address
    parameter integer CP_WAIT = 4
)(
    input  wire        clk,
    input  wire [23:1] a,
    input  wire        cyc,             // AS asserted and we own the bus
    input  wire        rw_n,
    input  wire        uds_n,
    input  wire        lds_n,

    output wire        sel,             // this cycle is ours
    output wire        sel_addr,        // same, from the address only
    output wire        ack,             // DTACK for it

    output wire        cp_cs,           // FPGA pin: LOW asserts /CS
    output wire        cp_iord,         // FPGA pin: HIGH asserts /IORD
    output wire        cp_iowr          // FPGA pin: HIGH asserts /IOWR
);

    // THE WHOLE $D8xxxx PAGE, not a tidy 64 bytes at the bottom of it.
    //
    // Only A2-A5 reach J12, so the card physically cannot distinguish $D80001
    // from $D80041 -- A6 is not wired to it. Real hardware therefore aliases
    // the register set across the entire page, and software relies on that:
    // AK_Sensors writes at $D80001 + reg*4 and reads back at $D80041 + reg*4,
    // sixty-four bytes higher. Decoding only the low 64 bytes accepted every
    // write and rejected every read, so the module could never be detected.
    //
    // The page is unused on A500, A2000 and A1200 alike, so claiming all of it
    // costs nothing. It also drops a 10-bit comparator out of the path to
    // AS_MB_n_OUT, which had pushed that path from 2.9 ns to 9.2 ns.
    wire in_window = (a[23:16] == BASE);

    // sel_addr excludes AS, like every other decode here, to keep it off the
    // path to AS_MB_n_OUT. It does need a strobe, or we would claim the bus
    // during the address phase before the CPU has said what it wants.
    assign sel_addr = in_window & (~lds_n | ~uds_n);
    assign sel      = cyc & sel_addr;

    reg [3:0] cnt = 4'd0;
    always @(posedge clk)
        if (!sel)                     cnt <= 4'd0;
        else if (cnt != CP_WAIT[3:0]) cnt <= cnt + 4'd1;

    assign ack = sel & (cnt == CP_WAIT[3:0]);

    // CS leads the strobes by a clock: the card sees itself selected with the
    // address already settled, then the read or write begins.
    wire active = sel & (cnt != 4'd0);

    assign cp_cs   = ~sel;              // low asserts, two inversions
    assign cp_iord = active &  rw_n;    // high asserts, one inversion
    assign cp_iowr = active & ~rw_n;

endmodule

`default_nettype wire
