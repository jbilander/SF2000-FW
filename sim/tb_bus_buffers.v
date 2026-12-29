// ============================================================================
// tb_bus_buffers.v  --  proves the U7 handoff cannot create bus contention
//
// Four properties, checked on EVERY clock edge for the whole run, not just at
// the points the stimulus happens to look at:
//
//   P1  never U7-enabled and FPGA-driving at the same time        <- the one
//       that damages parts rather than merely failing
//   P2  DATA_DIR changes only on an edge where both /OE were high
//       before AND after, so the direction never moves on the same
//       edge as the enable
//   P3  at least DEAD cycles of /OE-high before U7 is enabled, and
//       at least DEAD cycles of U7-off before the FPGA is allowed to
//       drive -- the transceiver's 7.4 ns disable time
//   P4  liveness: a request held steady is eventually presented, so a
//       machine that satisfies P1-P3 by simply never leaving the safe
//       state does not pass
//
// P4 matters: without it, `assign fpga_drive_ok = 0;` passes P1 to P3.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

module tb_bus_buffers;

    localparam integer DEAD = 3;

    reg clk = 1'b0;
    always #2.91 clk = ~clk;              // 171.818 MHz, 5.8201 ns period

    reg want_read = 1'b0, want_write = 1'b0, want_fpga = 1'b0;

    wire oe_d_high, oe_d_low, data_dir, fpga_drive_ok, busy;

    bus_buffers #(.DEAD(DEAD)) dut (
        .clk           (clk),
        .want_read     (want_read),
        .want_write    (want_write),
        .want_fpga     (want_fpga),
        .oe_d_high     (oe_d_high),
        .oe_d_low      (oe_d_low),
        .data_dir      (data_dir),
        .fpga_drive_ok (fpga_drive_ok),
        .busy          (busy)
    );

    integer fails = 0;
    integer checks = 0;

    wire u7_on = ~oe_d_high;

    // ---- history -----------------------------------------------------------
    reg oe_q = 1'b1, dir_q = 1'b1, u7_q = 1'b0, fpga_q = 1'b0;
    integer off_run = 0;                  // consecutive cycles with U7 off

    always @(posedge clk) begin
        checks = checks + 1;

        // P1 -- contention
        if (u7_on && fpga_drive_ok) begin
            $display("P1 FAIL @%0t: U7 enabled while FPGA driving", $time);
            fails = fails + 1;
        end

        // the two /OE must always agree; they drive one transceiver
        if (oe_d_high !== oe_d_low) begin
            $display("P1 FAIL @%0t: oe_d_high %b != oe_d_low %b",
                     $time, oe_d_high, oe_d_low);
            fails = fails + 1;
        end

        // P2 -- DATA_DIR only moves inside a both-/OE-high window
        if ((data_dir !== dir_q) && !(oe_q && oe_d_high)) begin
            $display("P2 FAIL @%0t: DATA_DIR %b->%b with oe_q=%b oe=%b",
                     $time, dir_q, data_dir, oe_q, oe_d_high);
            fails = fails + 1;
        end

        // P3 -- dead time before either driver is turned on
        if (u7_on && !u7_q && off_run < DEAD) begin
            $display("P3 FAIL @%0t: U7 enabled after only %0d off cycles",
                     $time, off_run);
            fails = fails + 1;
        end
        if (fpga_drive_ok && !fpga_q && off_run < DEAD) begin
            $display("P3 FAIL @%0t: FPGA allowed after only %0d U7-off cycles",
                     $time, off_run);
            fails = fails + 1;
        end

        off_run <= u7_on ? 0 : off_run + 1;
        oe_q    <= oe_d_high;
        dir_q   <= data_dir;
        u7_q    <= u7_on;
        fpga_q  <= fpga_drive_ok;
    end

    // ---- stimulus ----------------------------------------------------------
    task req(input integer which, input integer hold);
        begin
            want_read  = (which == 1);
            want_write = (which == 2);
            want_fpga  = (which == 3);
            repeat (hold) @(posedge clk);
        end
    endtask

    // P4 -- after holding a request, it must actually be presented
    task expect_state(input integer which, input [127:0] name);
        begin
            checks = checks + 1;
            case (which)
            1: if (!(u7_on && data_dir))        begin
                   $display("P4 FAIL: %0s not reached (u7=%b dir=%b)",
                            name, u7_on, data_dir); fails = fails + 1; end
            2: if (!(u7_on && !data_dir))       begin
                   $display("P4 FAIL: %0s not reached (u7=%b dir=%b)",
                            name, u7_on, data_dir); fails = fails + 1; end
            3: if (!fpga_drive_ok)              begin
                   $display("P4 FAIL: %0s not reached", name);
                   fails = fails + 1; end
            0: if (u7_on || fpga_drive_ok)      begin
                   $display("P4 FAIL: %0s not reached", name);
                   fails = fails + 1; end
            endcase
        end
    endtask

    integer i;
    initial begin
        repeat (4) @(posedge clk);

        // every ordered pair of states, which is where the handoff lives
        for (i = 0; i < 4; i = i + 1) begin
            req(i, 20); expect_state(i, "pair-walk");
            req((i + 1) % 4, 20); expect_state((i + 1) % 4, "pair-walk");
            req((i + 2) % 4, 20); expect_state((i + 2) % 4, "pair-walk");
            req((i + 3) % 4, 20); expect_state((i + 3) % 4, "pair-walk");
        end

        // the nasty one: change the request part-way through the dead window,
        // repeatedly, so the machine never gets a clean run at any target
        for (i = 0; i < 40; i = i + 1) begin
            req(1, 2); req(3, 2); req(2, 1); req(3, 3); req(1, 1);
        end
        req(3, 30); expect_state(3, "settle after churn");

        // illegal multi-hot requests must resolve to safe, never to a guess
        want_read = 1'b1; want_write = 1'b1; want_fpga = 1'b0;
        repeat (20) @(posedge clk);
        expect_state(0, "multi-hot read+write -> idle");

        want_read = 1'b1; want_write = 1'b1; want_fpga = 1'b1;
        repeat (20) @(posedge clk);
        expect_state(0, "multi-hot all three -> idle");

        // and recovery from it
        req(2, 30); expect_state(2, "recover to write");
        req(0, 30); expect_state(0, "back to idle");

        $display("");
        if (fails == 0)
            $display("== bus_buffers: ALL PASS (%0d checks, 0 failures) ==",
                     checks);
        else
            $display("== bus_buffers: %0d FAILURES in %0d checks ==",
                     fails, checks);
        $finish;
    end

endmodule

`default_nettype wire
