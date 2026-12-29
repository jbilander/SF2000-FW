// ============================================================================
// bus_buffers.v  --  Spitfire 2000: U7 data-transceiver handoff
//
// WHY THIS IS A STATE MACHINE AND NOT THREE assign STATEMENTS
//
// Three things can drive the local 3V3 data bus D0-D15_3V3: U7's B side, U10
// (our own 68SEC000) and U8 (the FPGA). U7 is a 74LVC162245A -- a real
// transceiver, not a FET switch -- so "U7 enabled" and "FPGA driving" are
// mutually exclusive at all times, including while resting in the read
// direction, where U7 is still actively driving the local bus.
//
// The rev 3A README states the contract this module exists to honour:
//
//   "Safest sequencing is to change DATA_DIR only while both /OE are high,
//    and to disable U7 before the FPGA starts driving the local bus."
//
// Getting this wrong is one of the few mistakes in this project that damages
// parts instead of merely not working: two low-impedance CMOS drivers into
// each other through the 162245's 30 ohm series resistors is a real current
// path, not a logic error.
//
// WHY DEAD IS NOT 1
//
// 74LVC162245A output disable time tPHZ/tPLZ from nOE is up to 7.4 ns over
// -40..+85 C at 3.3 V (enable tPZH/tPZL up to 6.3 ns). One clk_sys cycle is
// 5.8201 ns at the NTSC grid, so a single dead cycle does NOT cover it. Two
// (11.64 ns) is the floor; three (17.46 ns) is the default here because the
// dead window only costs latency when the DIRECTION CHANGES, and the one
// path that matters for throughput -- Fast RAM -- never enables U7 at all,
// so it pays nothing. A chip-RAM cycle is already waiting out ~280 ns of
// Amiga bus, where 17 ns is noise.
//
// SEQUENCE, on any change of request:
//
//   S_OFF  both /OE high, FPGA not driving, for DEAD cycles
//   S_DIR  still /OE high, DATA_DIR takes its new value   (one cycle, so the
//          direction never changes on the same edge as /OE)
//   S_ON   the requested state is finally presented
//
// Every rule above then holds with a full clock of separation rather than a
// simultaneous transition.
//
// DATA_DIR POLARITY, from the README, confirmed not inferred: "the A side
// faces the Amiga bus and the B side is the local 3V3 bus ... so DATA_DIR
// high is A -> B, a read." RN7 pulls it up, so high is both the resting
// state and the safe one.
// ============================================================================

`default_nettype none

module bus_buffers #(
    parameter integer DEAD = 3            // >= 2 required, see above
)(
    input  wire clk,

    // What the rest of the design wants. Expected to be at most one-hot; if
    // more than one is asserted the request is treated as idle, because the
    // safe answer to an ambiguous request is to put U7 away and drive nothing.
    input  wire want_read,                // U7 on,  A->B: Amiga drives local
    input  wire want_write,               // U7 on,  B->A: local drives Amiga
    input  wire want_fpga,                // U7 off, FPGA drives local

    // To the pins. Both are active-low enables: 1 = that byte of U7 is off.
    output wire oe_d_high,
    output wire oe_d_low,
    output wire data_dir,                 // 1 = A->B = read = resting state

    // Permission. AND this into EVERY FPGA driver of D0-D15_3V3; it is the
    // only thing standing between the FPGA and U7's output stage.
    output wire fpga_drive_ok,

    // High while the machine is between states, for anything that needs to
    // know a handoff is in progress (for example to hold off DTACK).
    output wire busy
);

    localparam [1:0] T_IDLE = 2'd0, T_READ = 2'd1,
                     T_WRITE = 2'd2, T_FPGA = 2'd3;
    localparam [1:0] S_OFF = 2'd0, S_DIR = 2'd1, S_ON = 2'd2;

    // An ambiguous request resolves to idle rather than to a priority winner:
    // if two requesters disagree we want U7 off, not whichever one we ranked
    // higher.
    wire [2:0] req = {want_fpga, want_write, want_read};
    wire       onehot = (req == 3'b001) || (req == 3'b010) || (req == 3'b100);
    wire [1:0] want = !onehot   ? T_IDLE
                    : want_fpga ? T_FPGA
                    : want_write? T_WRITE
                    :             T_READ;

    reg  [1:0] st  = S_OFF;
    reg  [1:0] cur = T_IDLE;              // what is presented on the pins
    reg  [1:0] tgt = T_IDLE;              // what we are moving towards

    // Wide enough for DEAD itself, not DEAD-1: the counter is loaded with
    // DEAD and compared against zero.
    localparam integer CW = (DEAD < 2) ? 2 : $clog2(DEAD + 1);
    reg [CW-1:0] dead_cnt = DEAD[CW-1:0];

    reg dir_r = 1'b1;                     // resting direction is read

    always @(posedge clk) begin
        case (st)

        // Everything off. Wait out the transceiver's disable time, then take
        // the request as it stands at the end of the window -- not as it
        // stood when we entered, so a request that changes its mind during
        // the dead window does not need a second pass.
        S_OFF: begin
            cur <= T_IDLE;
            if (dead_cnt != {CW{1'b0}}) begin
                dead_cnt <= dead_cnt - {{(CW-1){1'b0}}, 1'b1};
            end else if (want != T_IDLE) begin
                tgt <= want;
                st  <= S_DIR;
            end
        end

        // /OE has been high for DEAD cycles, so the direction may move now.
        // This state exists only to keep DATA_DIR off the same clock edge as
        // /OE; it is one cycle and does nothing else.
        S_DIR: begin
            dir_r <= (tgt == T_WRITE) ? 1'b0 : 1'b1;
            st    <= S_ON;
        end

        S_ON: begin
            cur <= tgt;
            if (want != tgt) begin        // anything changes -> back to safe
                st       <= S_OFF;
                dead_cnt <= DEAD[CW-1:0];
            end
        end

        default: begin
            st       <= S_OFF;
            dead_cnt <= DEAD[CW-1:0];
        end
        endcase
    end

    wire u7_on = (cur == T_READ) || (cur == T_WRITE);

    assign oe_d_high     = ~u7_on;        // 1 = off
    assign oe_d_low      = ~u7_on;
    assign data_dir      = dir_r;
    assign fpga_drive_ok = (cur == T_FPGA);
    assign busy          = (st != S_ON) || (cur != want);

endmodule

`default_nettype wire
