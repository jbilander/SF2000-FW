`timescale 1ns/1ps
//
// sdram_model_checked.v -- behavioural SDRAM with TIMING ENFORCEMENT.
//
// NOTE the 1ps precision. At 100ps the 11.747 ns grid period rounds to 11.8,
// a 0.45% error, which is enough to turn a genuine tRFC violation (6 clocks
// against a 60 ns minimum, which has no slack at all) into a pass.
//
// The point of this model is to FAIL, loudly, when the controller violates a
// timing parameter. A model that decodes commands and pipelines CAS but
// enforces nothing will happily report "faster" for a controller that stalls
// on real silicon.
//
// SF2000 rev 3A: the defaults are the Alliance Memory AS4C8M16SA -6 AC
// table (U11, 128 Mbit, 8M x16 x4). The BOM's preferred part is the ISSI
// IS42S16800J-5BL, also 128 Mbit, and the -6 Alliance device is the slower
// alternate, so taking the -6 numbers as the default is the conservative
// choice -- a controller that satisfies these satisfies the -5 as well.
//
// This comment used to say AS4C16M16SA, the 256 Mbit 4M x16 x4 part. That
// was wrong and worth correcting rather than leaving: the rev 3A footprint
// is 128 Mbit ONLY. Ball G1 is the 256 Mbit part's A12 and a no-connect on
// the 128 Mbit devices, and rev 3A ties it to GND, so A12 is not routed to
// the FPGA at all -- a 24-bit address bus cannot reach 256 Mbit anyway. The
// AC timings themselves were and are correct; only the part name was.
//
// All timings are in NANOSECONDS so the model stays valid at any clock
// rate. Override for the -7 grade with
//   T_RCD_NS=21, T_RP_NS=21, T_RFC_NS=63
// which is the only other grade the rev 3A BOM might ship, and which is still
// legal at 85 MHz because tCK at CL2 is 10 ns for both grades.
//
// Added over the base64_gateware version, which did not enforce them:
//   * tWR  -- last write data to PRECHARGE, same bank. A controller that
//             precharges too soon after a WRITE loses the write on silicon
//             but looks perfect in a model that ignores it.
//   * tRRD -- ACTIVATE to ACTIVATE, DIFFERENT banks. Bounds how fast the
//             open-row logic may walk across banks.
//
module sdram_model_checked #(
    parameter integer CAS_LAT  = 2,      // must match the controller's mode reg
    parameter real    T_RCD_NS = 18.0,   // ACTIVATE -> READ/WRITE, same bank
    parameter real    T_RP_NS  = 18.0,   // PRECHARGE -> ACTIVATE, same bank
    parameter real    T_RAS_NS = 42.0,   // ACTIVATE -> PRECHARGE, same bank (min)
    parameter real    T_RC_NS  = 60.0,   // ACTIVATE -> ACTIVATE, same bank
    parameter real    T_RFC_NS = 60.0,   // REFRESH -> any command
    parameter real    T_RRD_NS = 12.0,   // ACTIVATE -> ACTIVATE, other bank
    parameter real    T_WR_NS  = 12.0,   // last write data -> PRECHARGE
    parameter real    T_AC_NS  = 5.0,     // CLK edge -> read data valid, MAX
    // 8192 rows in 64 ms. SET THIS TO MATCH THE PART: rev 3A is 128 Mbit
    // with ROW_BITS=12, which is 4096 rows and therefore 15625.0, and
    // leaving the default in place halves the guard below. That cost an
    // afternoon -- all four PAL runs of tb_sdram_sf2000 reported "refresh
    // interval exceeded 2x tREFI" against a threshold that was wrong, while
    // the controller's own T_REFI of 2660 (15.5 us) was correct all along.
    parameter real    T_REFI_NS= 7812.5, // average refresh interval (8192/64ms)
    parameter real    T_IS_NS  = 1.5,    // input setup before CLK edge  (tIS)
    parameter real    T_IH_NS  = 0.8,    // input hold after CLK edge    (tIH)
    parameter integer ADDR_BITS= 24      // linear word address width (full 13-bit row)
)(
    input  wire        clk,
    input  wire [12:0] a,
    input  wire [1:0]  ba,
    inout  wire [15:0] dq,
    input  wire [1:0]  dqm,
    input  wire        cke, cs_n, ras_n, cas_n, we_n
);
    // ---- storage ---------------------------------------------------------
    reg [15:0] mem [0:(1<<ADDR_BITS)-1];
    reg [12:0] row  [0:3];
    reg        active[0:3];

    // ---- per-bank timestamps --------------------------------------------
    real t_act [0:3];      // last ACTIVATE
    real t_pre [0:3];      // last PRECHARGE
    real t_wr  [0:3];      // last WRITE data accepted
    real t_act_any;        // last ACTIVATE to ANY bank (for tRRD)
    real t_ref;            // last REFRESH
    real t_last_ref;       // for interval checking

    // ---- CAS pipeline ----------------------------------------------------
    reg [15:0] pipe  [0:7];
    reg [7:0]  pipe_v;
    reg [15:0] dq_o;
    reg        dq_oe;

    integer i, n_err, n_ref, n_rd, n_wrt, n_act;
    integer init_done;

    // ---- input setup and hold (tIS / tIH) --------------------------------
    // READ THIS BEFORE TRUSTING IT. These two checks measure the IDEAL phase
    // relationship between the controller's launch edge and this model's clock
    // edge, because that is all a zero-delay simulation has. They know nothing
    // about clock-to-pad, pad-to-register, board flight time or clock skew, so
    // they CANNOT stand in for the Timing Analyzer -- the real write-setup
    // failure on this design (-0.500 ns at Slow 85 C) sailed through here
    // unnoticed for the entire project, because until now there was no check at
    // all and even with one the ideal number is comfortable.
    //
    // What they do catch is a gross error: a phase near 0 or near 360 degrees,
    // a sign flip, a testbench wired to the wrong clock. Before these existed a
    // phase of 2 degrees passed clean, which is the kind of silence that makes
    // a regression worse than useless.
    real t_in_chg;         // last change on any synchronous input
    real t_clk_edge;       // last rising clock edge

    initial begin t_in_chg = -1000.0; t_clk_edge = -1000.0; end

    task stamp_input;
        begin
            t_in_chg = $realtime;
            // tIH: nothing may move until T_IH_NS after the edge we just passed.
            if (init_done && (t_clk_edge > 0.0)
                          && (($realtime - t_clk_edge) < T_IH_NS)
                          && ($realtime != t_clk_edge))
                err("tIH violated: input changed too soon after the CLK edge");
        end
    endtask

    always @(a or ba or dqm or cke or cs_n or ras_n or cas_n or we_n)
        stamp_input;

    // dq SEPARATELY, and only while the model is not driving it.
    //
    // This was in the list above, unconditionally, and that was wrong: during a
    // read the model's OWN tAC-delayed output lands on dq and re-triggered the
    // block, stamping t_in_chg and then failing the tIS check at the model's
    // own next clock edge. The model was setup-checking its own output.
    //
    // It stayed hidden for the whole project because at 85.9 MHz tAC 5.0 ns
    // leaves 6.64 ns to the next edge, comfortably past tIS 1.5. At 171.8 MHz
    // tAC 4.8 of a 5.820 ns period leaves 1.02 ns and it fires on every single
    // read -- 542 of them in one DTACK run, all spurious. dq is an input to
    // this model only when the controller drives it, which is exactly !dq_oe.
    // Rise immediately with dq_oe, fall tAC+margin after it. Written as an OR
    // of the immediate signal and a delayed copy rather than as a delayed
    // non-blocking assignment: Verilator did not honour `<= #d` here, the gate
    // fell early, and the release to Z was still being stamped.
    wire dq_oe_late; assign #(T_AC_NS + 0.2) dq_oe_late = dq_oe;
    wire dq_driving = dq_oe || dq_oe_late;

    always @(dq) if (!dq_driving) stamp_input;

    // tAC modelled explicitly. Without it the model presents read data the
    // instant its clock edge arrives, which hides the entire read-capture
    // problem: at 85.9 MHz tAC is 5.0 ns of an 11.64 ns period, and where the
    // sampling edge sits relative to that is the difference between a design
    // that closes and one that misses by 2.5 ns.
    assign #T_AC_NS dq = dq_oe ? dq_o : 16'bz;
    // Is the MODEL driving dq, as seen at the pin? The tIS/tIH watcher below
    // gates on this, and getting it right took three attempts:
    //
    //   raw dq_oe        -- misses the tail. dq_oe drops at the clock edge but
    //                       the pin does not go to Z until tAC later, so the
    //                       release was stamped as an input change.
    //   assign #tAC      -- races. The gate and the data it gates then change
    //                       at the same instant and the watcher can evaluate
    //                       first, so it still fired on every read.
    //   rise early, fall late (below) -- correct, and obviously so: the window
    //                       strictly contains every transition the model's own
    //                       output path can cause.
    //
    // Together these accounted for all 542 false tIS violations at 24x. None
    // of them existed at 12x, where tAC 5.0 of an 11.64 ns period leaves
    // 6.64 ns to the next edge and the check passed by luck rather than by
    // being right.
    wire [3:0] cmd = {cs_n, ras_n, cas_n, we_n};

    localparam [3:0] C_NOP = 4'b0111, C_ACT = 4'b0011, C_RD  = 4'b0101,
                     C_WR  = 4'b0100, C_PRE = 4'b0010, C_REF = 4'b0001,
                     C_MRS = 4'b0000;

    function [ADDR_BITS-1:0] lin(input [12:0] r, input [1:0] b, input [8:0] c);
        lin = {r[ADDR_BITS-12:0], b, c};
    endfunction

    task err(input [1023:0] msg);
        begin
            n_err = n_err + 1;
            $display("  *** SDRAM TIMING VIOLATION @%0.1f ns: %0s", $realtime, msg);
        end
    endtask

    initial begin
        dq_oe = 0; pipe_v = 0; n_err = 0; n_ref = 0; init_done = 0;
        n_rd = 0; n_wrt = 0; n_act = 0;
        t_ref = 0.0; t_last_ref = 0.0; t_act_any = -1e9;
        for (i=0;i<4;i=i+1) begin
            row[i]=0; active[i]=0; t_act[i]=-1e9; t_pre[i]=-1e9; t_wr[i]=-1e9;
        end
        for (i=0;i<(1<<ADDR_BITS);i=i+1) mem[i] = 16'hA5A5;
    end

    always @(posedge clk) begin
        // tIS: inputs must have been stable for T_IS_NS before this edge.
        if (init_done && (t_in_chg > 0.0) && (($realtime - t_in_chg) < T_IS_NS))
            err("tIS violated: input changed too close to the CLK edge");
        t_clk_edge = $realtime;
    end

    always @(posedge clk) if (cke) begin
        // CAS pipeline
        for (i=7;i>0;i=i-1) begin pipe[i] <= pipe[i-1]; pipe_v[i] <= pipe_v[i-1]; end
        pipe_v[0] <= 1'b0;

        case (cmd)
        // ------------------------------------------------------------------
        C_ACT: begin
            if (active[ba])
                err("ACTIVATE to a bank that is already ACTIVE (missing PRECHARGE)");
            if (($realtime - t_pre[ba]) < T_RP_NS)
                err("tRP violated: ACTIVATE too soon after PRECHARGE");
            if (($realtime - t_act[ba]) < T_RC_NS)
                err("tRC violated: ACTIVATE to ACTIVATE, same bank, too close");
            if (($realtime - t_act_any) < T_RRD_NS)
                err("tRRD violated: ACTIVATE to ACTIVATE, different banks, too close");
            if (($realtime - t_ref) < T_RFC_NS)
                err("tRFC violated: command issued too soon after REFRESH");
            row[ba] = a; active[ba] = 1'b1; t_act[ba] = $realtime;
            t_act_any = $realtime; n_act = n_act + 1;
        end
        // ------------------------------------------------------------------
        C_RD: begin
            if (!active[ba])
                err("READ to a bank that is not ACTIVE");
            if (($realtime - t_act[ba]) < T_RCD_NS)
                err("tRCD violated: READ too soon after ACTIVATE");
            if (($realtime - t_ref) < T_RFC_NS)
                err("tRFC violated: READ too soon after REFRESH");
            if (a[10])
                err("A10 high on READ: auto-precharge, which this open-row controller must never use");
            pipe[0]   <= mem[lin(row[ba], ba, a[8:0])];
            pipe_v[0] <= 1'b1;
            n_rd = n_rd + 1;
        end
        // ------------------------------------------------------------------
        C_WR: begin
            if (!active[ba])
                err("WRITE to a bank that is not ACTIVE");
            if (($realtime - t_act[ba]) < T_RCD_NS)
                err("tRCD violated: WRITE too soon after ACTIVATE");
            if (($realtime - t_ref) < T_RFC_NS)
                err("tRFC violated: WRITE too soon after REFRESH");
            if (a[10])
                err("A10 high on WRITE: auto-precharge, which this open-row controller must never use");
            if (!dqm[0]) mem[lin(row[ba], ba, a[8:0])][7:0]  = dq[7:0];
            if (!dqm[1]) mem[lin(row[ba], ba, a[8:0])][15:8] = dq[15:8];
            // tWR runs from the cycle the data is accepted, masked or not.
            t_wr[ba] = $realtime;
            n_wrt = n_wrt + 1;
        end
        // ------------------------------------------------------------------
        C_PRE: begin
            for (i=0;i<4;i=i+1)
                if (a[10] || (i == ba)) begin
                    if (active[i] && ($realtime - t_act[i]) < T_RAS_NS)
                        err("tRAS violated: PRECHARGE too soon after ACTIVATE");
                    if (active[i] && ($realtime - t_wr[i]) < T_WR_NS)
                        err("tWR violated: PRECHARGE too soon after WRITE data");
                    if (active[i]) t_pre[i] = $realtime;
                    active[i] = 1'b0;
                end
        end
        // ------------------------------------------------------------------
        C_REF: begin
            for (i=0;i<4;i=i+1)
                if (active[i]) err("REFRESH issued with a bank still ACTIVE");
            if (init_done && ($realtime - t_last_ref) > T_REFI_NS*2.0)
                err("refresh interval exceeded 2x tREFI - retention at risk");
            t_ref = $realtime; t_last_ref = $realtime;
            n_ref = n_ref + 1;
        end
        C_MRS: init_done = 1;
        default: ;
        endcase
    end

    // Drive DQ from the memory's OWN RISING EDGE, which is what the silicon
    // does, and let T_AC_NS on the assign above provide the separation.
    //
    // base64_gateware drove DQ from the END of the posedge block, putting the
    // model's output update and the controller's "rdata <= sdram_dq" on the
    // same edge with nothing between them: a delta-cycle race whose winner
    // depends on the simulator. Verilator loses it and EVERY READ RETURNS ZERO
    // while all timing checks still pass -- a model reporting a flawless
    // controller that moves no data.
    //
    // Moving the drive to the negedge fixed that race, but it was a workaround
    // for a missing tAC rather than the truth, and it puts data on the bus half
    // a period before the real part would. With tAC modelled, 5.0 ns is far
    // larger than any delta, so the race is gone and the edge can go back where
    // the datasheet puts it. The data window is then
    //
    //     [memory edge + tAC, next memory edge + tAC]
    //
    // which is what makes the controller's falling-edge capture land in the
    // middle of the eye rather than 0.8 ns after it opens.
    always @(posedge clk) if (cke) begin
        if (pipe_v[CAS_LAT-1]) begin dq_o <= pipe[CAS_LAT-1]; dq_oe <= 1'b1; end
        else                        dq_oe <= 1'b0;
    end

    task report;
        begin
            $display("  SDRAM model: %0d ACT, %0d RD, %0d WR, %0d refreshes, %0d TIMING VIOLATIONS %0s",
                     n_act, n_rd, n_wrt, n_ref, n_err, (n_err==0) ? "" : "   <<<<<< BAD");
        end
    endtask
endmodule
