// ---------------------------------------------------------------------------
// sdram_bist.v -- SF2000 rev 3A, SDRAM self test.
//
// Two jobs, and the second is the reason it exists at all:
//
//   1. On hardware, it is the first thing worth programming into a new board:
//      it walks the whole sweep, verifies every word, and says pass or fail on
//      the one LED, with no CPU, no Amiga bus and no SD card involved.
//
//   2. In the build, it gives sdram_ctrl something to talk to. Without a
//      requester the synthesiser sees a controller whose outputs nothing reads
//      and whose inputs nothing drives, and optimises most of it away -- which
//      would make the resource figure and the 85 MHz timing result meaningless,
//      exactly the two numbers the build is being run to get.
//
// The pattern is a function of the FULL address, so a swapped or stuck address
// line shows up as a data mismatch instead of passing by luck -- which a
// constant or counter pattern would let it do.
//
// A linear sweep from zero walks the address map in the order the controller
// splits it: all 512 columns of a row, then the four banks, then on to the next
// row. So it exercises row hits, bank changes and row changes in their natural
// proportions rather than needing special cases.
// ---------------------------------------------------------------------------

`default_nettype none

module sdram_bist #(
    // Words tested = 2^SWEEP_BITS. 16 covers every column, all four banks and
    // 32 rows: around 1.5 ms at 85 MHz, which is long enough to span several
    // refresh intervals and short enough to watch.
    parameter integer SWEEP_BITS = 16
)(
    input  wire        clk,
    input  wire        reset,
    input  wire        ready,        // controller init complete

    // ---- sdram_ctrl request port ----
    output reg         req,
    output reg         we,
    output reg         wr_valid,
    output reg  [23:0] addr,
    output reg  [15:0] wdata,
    output wire [1:0]  byte_en,
    input  wire        ack,
    input  wire [15:0] rdata,

    // ---- status ----
    output reg         running,
    output reg         done,
    output reg         failed,
    output reg  [23:0] fail_addr,
    output reg  [15:0] fail_got,
    output reg  [15:0] fail_want
);

    assign byte_en = 2'b11;          // word accesses throughout

    localparam [23:0] LAST = (24'd1 << SWEEP_BITS) - 24'd1;

    // Address-derived pattern. The high address bits are folded back into both
    // bytes so that two addresses differing only above bit 15 do not produce
    // the same word.
    function [15:0] pat(input [23:0] a);
        pat = {a[15:8], a[7:0]} ^ {a[23:16], a[23:16]} ^ 16'hA5A5;
    endfunction

    localparam [2:0] S_IDLE   = 3'd0,
                     S_LAUNCH = 3'd1,
                     S_ACCESS = 3'd2,
                     S_GAP    = 3'd3,
                     S_DONE   = 3'd4;

    reg [2:0]  state;
    reg [23:0] idx;
    reg        phase_rd;             // 0 = write sweep, 1 = read-and-verify

    always @(posedge clk) begin
        if (reset) begin
            state     <= S_IDLE;
            idx       <= 24'd0;
            phase_rd  <= 1'b0;
            req       <= 1'b0;
            we        <= 1'b0;
            wr_valid  <= 1'b0;
            addr      <= 24'd0;
            wdata     <= 16'd0;
            running   <= 1'b0;
            done      <= 1'b0;
            failed    <= 1'b0;
            fail_addr <= 24'd0;
            fail_got  <= 16'd0;
            fail_want <= 16'd0;
        end else begin
            case (state)

            S_IDLE:
                if (ready) begin
                    state    <= S_LAUNCH;
                    idx      <= 24'd0;
                    phase_rd <= 1'b0;
                    running  <= 1'b1;
                end

            // Present the access. wr_valid rises with req here rather than
            // later: there is no 68000 in this path, so the data is ready at
            // the same instant the address is.
            S_LAUNCH: begin
                addr     <= idx;
                we       <= ~phase_rd;
                wdata    <= pat(idx);
                wr_valid <= ~phase_rd;
                req      <= 1'b1;
                state    <= S_ACCESS;
            end

            S_ACCESS:
                if (ack) begin
                    req      <= 1'b0;
                    wr_valid <= 1'b0;
                    // Latch the FIRST failure only, so the LED reports where it
                    // went wrong rather than wherever it last went wrong.
                    if (phase_rd && (rdata != pat(idx)) && !failed) begin
                        failed    <= 1'b1;
                        fail_addr <= idx;
                        fail_got  <= rdata;
                        fail_want <= pat(idx);
                    end
                    state <= S_GAP;
                end

            // One idle cycle with req low. sdram_ctrl parks in S_ACK_WAIT until
            // it sees req deasserted before it will accept another access, so
            // launching straight from S_ACCESS would hang waiting for an ack
            // that the controller is not going to produce.
            S_GAP:
                if (idx == LAST) begin
                    if (phase_rd) begin
                        state   <= S_DONE;
                        running <= 1'b0;
                        done    <= 1'b1;
                    end else begin
                        phase_rd <= 1'b1;        // writes done, now verify
                        idx      <= 24'd0;
                        state    <= S_LAUNCH;
                    end
                end else begin
                    idx   <= idx + 24'd1;
                    state <= S_LAUNCH;
                end

            S_DONE: ;                            // hold the result

            default: state <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
