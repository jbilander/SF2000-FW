`timescale 1ns/1ps
// ---------------------------------------------------------------------------
// tb_dtack.v -- how many wait states does a 68000 actually insert?
//
// Drives genuine MC68000 bus cycles (S0..S7, /AS at the rising edge of S2,
// DTACK sampled at the falling edge at the end of S4 and at every wait cycle
// after it, read data latched on the falling edge of S6) into sdram_ctrl
// through a minimal bus interface, and counts the wait states the processor is
// forced to insert.
//
// This exists because arithmetic kept giving me the wrong answer. Three
// separate hand calculations of this budget disagreed with each other; the
// errors were applying the DTACK deadline to the data path, dropping the
// capture register's cycle, and forgetting that CL2 is illegal above 100 MHz.
// A testbench does not make those mistakes.
//
// The board's analogue delays are parameters, not assumptions baked into the
// logic, so they can be swept. Defaults are the values used in the analysis.
// ---------------------------------------------------------------------------

module tb_dtack;

    // ---- the board, in nanoseconds ------------------------------------
    parameter real T_CO        = 8.0;   // CPU clk -> /AS, address at the FPGA pin
    parameter real T_DTACK_OUT = 5.0;   // FPGA DTACK -> CPU pin, through the CBT
    parameter real T_DSU       = 5.0;   // DTACK setup the 68000 needs
    parameter real T_DRV       = 5.75;  // FPGA data -> CPU pin (no buffer:
                                        // the CBT/LVC are on the 5 V side and
                                        // never see a Fast RAM access)
    parameter real T_DATA_SU   = 10.0;  // read-data setup the 68000 needs

    // ---- NTSC grid: the tighter of the two standards -------------------
    parameter real TS   =  5.820106;    // clk_sys,  7M x 24
    parameter real TC   = 23.280424;    // CLKCPU,   7M x 6
    parameter real PHI  =  2.275;       // CLK_SDRAM phase MINUS t_co: the real
                                    // part is 7275 ps (70 taps, 450.00 deg)
                                    // but this testbench drives the SDRAM
                                    // pins with zero delay from the launch
                                    // edge, so t_co (5.0 ns) is compressed
                                    // out of both this and PHIC below.
                                    // Leaving it in violated tIS on every
                                    // command, which is what caught it.
    parameter real PHIC =  3.003;       // capture phase minus t_co; real part
                                    // is 3845 ps (37 taps, 237.86 deg)

    // DTACK_SRC 0 = registered from ack        (conservative)
    //           1 = combinational from ack_early (aggressive)
    //           2 = combinational from ack, held (WHAT fastmem_zii DOES)
    //
    // Mode 2 was added when fastmem_zii went in. Mode 1 cannot be used by a
    // real requester on this board: ack_early is paired with rdata_live, which
    // is the raw DQ pads, and latching those into a clk_sys register misses
    // setup by about 5 ns at 5.820 ns. Mode 0 is pessimistic by one clk_sys
    // against what fastmem actually builds -- its fm_dtack_n is combinational
    // from ack, held by fm_hold until AS rises, exactly as modelled here.
    parameter integer DTACK_SRC = 1;

    // SPECULATIVE START. 0 = the access begins when /AS reaches the FPGA, as
    // the 12x build does. 1 = it begins half a CPU clock earlier, on the
    // address going valid at S1.
    //
    // At 12x this was an optimisation nobody needed. At 24x it is the whole
    // ballgame: clk_sys is 5.820 ns, so a CPU clock-to-/AS delay of more than
    // about 2.7 ns pushes the capture into the next clk_sys slot and costs a
    // wait state. No real 68SEC000 is that fast. The address, though, is valid
    // from S1 -- 11.64 ns earlier -- and the FPGA GENERATES CLKCPU, so it knows
    // exactly where S1 is and can start on the decode without waiting to be
    // told by /AS.
    parameter integer SPEC_START = 0;

    reg clk_sys = 1'b0, clk_cpu = 1'b0, clk_dev = 1'b0, clk_cap = 1'b0;
    always #(TS/2.0) clk_sys = ~clk_sys;
    always #(TC/2.0) clk_cpu = ~clk_cpu;
    initial begin #(PHI);  forever #(TS/2.0) clk_dev = ~clk_dev; end
    initial begin #(PHIC); forever #(TS/2.0) clk_cap = ~clk_cap; end

    reg reset = 1'b1;
    initial begin repeat (8) @(posedge clk_sys); reset <= 1'b0; end

    // ---- CPU pins, and their delayed arrival at the FPGA ---------------
    reg         as_n_cpu  = 1'b1;
    reg         as_n_early = 1'b1;   // the S1 speculative trigger
    reg         uds_n_cpu = 1'b1, lds_n_cpu = 1'b1;
    reg         rw_n_cpu  = 1'b1;
    reg  [23:0] a_cpu     = 24'h0;

    wire        AS_n;  assign #(T_CO) AS_n  = as_n_cpu;
    wire        AS_n_e; assign #(T_CO) AS_n_e = as_n_early;
    // What the controller actually starts on.
    wire        AS_n_start = (SPEC_START != 0) ? AS_n_e : AS_n;
    wire        UDS_n; assign #(T_CO) UDS_n = uds_n_cpu;
    wire        LDS_n; assign #(T_CO) LDS_n = lds_n_cpu;
    wire        RW_n;  assign #(T_CO) RW_n  = rw_n_cpu;
    wire [23:0] A;     assign #(T_CO) A     = a_cpu;

    // DTACK coming back, and the copy the CPU may legally sample: a signal is
    // only "seen" at an edge if it settled T_DSU before it, which is exactly
    // what a second delayed copy models.
    wire dtack_n_fpga;
    wire dtack_n_cpu;     assign #(T_DTACK_OUT) dtack_n_cpu   = dtack_n_fpga;
    wire dtack_n_sampled; assign #(T_DSU)       dtack_n_sampled = dtack_n_cpu;

    wire [15:0] d_fpga;
    wire [15:0] d_cpu;     assign #(T_DRV)     d_cpu     = d_fpga;
    wire [15:0] d_sampled; assign #(T_DATA_SU) d_sampled = d_cpu;

    // ---- bus interface: /AS straight into the FSM, no capture register --
    wire sel = !AS_n_start && (A[23:21] == 3'b001);
    wire ack, ack_early, ready;
    wire [15:0] rdata, rdata_live;

    // DTACK must be HELD once asserted, not pulsed. ack_early is high for a
    // single clk_sys cycle; a purely combinational DTACK from it is an 11.6 ns
    // pulse, and if that pulse does not straddle the CPU's sampling edge the
    // processor never sees it and the cycle hangs forever. The first version of
    // this testbench did exactly that and deadlocked on the first write.
    //
    // So: assert combinationally the instant ack_early appears (that is where
    // the 13.28 ns of margin comes from) and latch it until /AS rises.
    reg dtack_hold = 1'b0;
    always @(posedge clk_sys or posedge AS_n)
        if (AS_n)                       dtack_hold <= 1'b0;
        else if (sel && ack_early)      dtack_hold <= 1'b1;

    reg dtack_reg_n = 1'b1;
    always @(posedge clk_sys or posedge AS_n)
        if (AS_n)          dtack_reg_n <= 1'b1;
        else if (ack)      dtack_reg_n <= 1'b0;

    // Mode 2: the fastmem_zii shape -- combinational the instant ack appears,
    // latched until /AS rises, because ack is a single-cycle pulse too.
    reg dtack_hold_ack = 1'b0;
    always @(posedge clk_sys or posedge AS_n)
        if (AS_n)            dtack_hold_ack <= 1'b0;
        else if (sel && ack) dtack_hold_ack <= 1'b1;

    assign dtack_n_fpga = (DTACK_SRC == 0) ? dtack_reg_n
                        : (DTACK_SRC == 2) ? !(dtack_hold_ack || (sel && ack))
                                           : !(dtack_hold || (sel && ack_early));

    reg [15:0] rdata_held;
    // Now sourced from the REGISTERED rdata, captured on clk_cap, rather than
    // combinationally off the pins. That is the path the 24x budget models and
    // the one that has to work on real silicon.
    always @(posedge clk_sys)
        if ((DTACK_SRC == 2) ? ack : ack_early) rdata_held <= rdata;
    assign d_fpga = rdata_held;

    // ---- DUT ------------------------------------------------------------
    wire [12:0] sa; wire [1:0] sba, sdqm; wire sclk, scke, scs, sras, scas, swe;
    wire [15:0] dq;

    // IS42S16800J-5 at 24x / CL3. Row timings are LOOSER in cycles than the
    // Alliance -6 needed at 12x despite the period halving, because the ISSI
    // -5 improves every one of them in nanoseconds.
    sdram_ctrl #(
        .CLK_HZ  (171_818_182), .CAS_LAT (3), .RD_PIPE (2),
        .T_RCD   (3),  .T_RP  (3),  .T_RAS (7),  .T_RFC (10),
        .T_REFI  (2660), .ROW_BITS (12)
    ) u_sdram (
        .clk(clk_sys), .clk_cap(clk_cap), .reset(reset),
        .req(sel), .we(!RW_n), .wr_valid(1'b1),
        .addr(A), .wdata(16'hBEEF), .byte_en({!UDS_n, !LDS_n}),
        .ack(ack), .ack_early(ack_early),
        .rdata(rdata), .rdata_live(rdata_live), .ready(ready),
        .sdram_a(sa), .sdram_ba(sba), .sdram_dqm(sdqm), .sdram_clk(sclk),
        .sdram_cke(scke), .sdram_cs_n(scs), .sdram_ras_n(sras),
        .sdram_cas_n(scas), .sdram_we_n(swe), .sdram_dq(dq)
    );

    // Same model, no edits -- it was already fully parameterised and its CAS
    // pipeline is 8 deep, so CL3 indexes well inside it.
    sdram_model_checked #(
        .CAS_LAT  (3),
        .T_RCD_NS (15.0), .T_RP_NS  (15.0), .T_RAS_NS (38.0),
        .T_RC_NS  (55.0), .T_RFC_NS (55.0), .T_RRD_NS (10.0),
        .T_WR_NS  (12.0), .T_AC_NS  (4.8),  .T_REFI_NS(15625.0)
    ) u_mem (
        .clk(clk_dev), .cke(scke), .cs_n(scs), .ras_n(sras), .cas_n(scas),
        .we_n(swe), .ba(sba), .a(sa), .dqm(sdqm), .dq(dq)
    );

    // ---- the 68000 ------------------------------------------------------
    integer waits, total_waits, n_cycles, max_waits;

    task bus_cycle(input [23:0] addr, input rd);
        begin
            waits = 0;
            @(posedge clk_cpu);                       // S0
            @(negedge clk_cpu) begin                  // S1: address goes valid
                a_cpu <= addr; rw_n_cpu <= rd;
                as_n_early <= 1'b0;                   // speculative trigger
            end
            @(posedge clk_cpu) begin                  // S2: /AS, and DS on a read
                as_n_cpu <= 1'b0;
                if (rd) begin uds_n_cpu <= 1'b0; lds_n_cpu <= 1'b0; end
            end
            @(negedge clk_cpu);                       // S3
            @(posedge clk_cpu)                        // S4: DS asserts here on a write
                if (!rd) begin uds_n_cpu <= 1'b0; lds_n_cpu <= 1'b0; end

            // End of S4, and every wait cycle after it.
            @(negedge clk_cpu);
            while (dtack_n_sampled !== 1'b0) begin
                waits = waits + 1;
                @(negedge clk_cpu);
                if (waits > 20) begin
                    $display("  TIMEOUT: DTACK never arrived for %06h", addr);
                    $finish;
                end
            end

            @(posedge clk_cpu);                       // S5 -> S6
            @(negedge clk_cpu);                       // end of S6: data latched
            @(posedge clk_cpu) begin                  // S7: release
                as_n_cpu <= 1'b1; as_n_early <= 1'b1; uds_n_cpu <= 1'b1; lds_n_cpu <= 1'b1;
            end
            @(negedge clk_cpu);

            total_waits = total_waits + waits;
            n_cycles    = n_cycles + 1;
            if (waits > max_waits) max_waits = waits;
        end
    endtask

    task report(input [127:0] name, input integer expect_w);
        $display("  %-34s %d wait state%s %s", name, waits,
                 (waits == 1) ? " " : "s",
                 (waits <= expect_w) ? "" : "  <-- MORE THAN EXPECTED");
    endtask

    integer i;
    initial begin
        total_waits = 0; n_cycles = 0; max_waits = 0;
        wait (ready === 1'b1);
        repeat (4) @(posedge clk_cpu);

        $display("");
        $display("68000 bus cycles into sdram_ctrl, NTSC, DTACK from %s",
                 (DTACK_SRC == 0) ? "registered ack" : "combinational ack_early");
        $display("  t_co %0.1f  dtack_out %0.1f  dtack_su %0.1f  data_drv %0.1f  data_su %0.1f",
                 T_CO, T_DTACK_OUT, T_DSU, T_DRV, T_DATA_SU);
        $display("");

        bus_cycle(24'h200000, 1'b1); report("row miss, read",       2);
        bus_cycle(24'h200002, 1'b1); report("row hit, read",        1);
        bus_cycle(24'h200004, 1'b1); report("row hit, read",        1);
        bus_cycle(24'h200006, 1'b0); report("row hit, write",       1);
        bus_cycle(24'h208000, 1'b1); report("row MISS (new row)",   2);
        bus_cycle(24'h208002, 1'b1); report("row hit, read",        1);

        $display("");
        $display("  sweeping 400 accesses to catch refresh collisions...");
        for (i = 0; i < 400; i = i + 1)
            bus_cycle(24'h200000 + ((i * 2) % 'h200), (i % 3) != 0);

        $display("");
        $display("  %0d cycles, %0d wait states total, worst case %0d",
                 n_cycles, total_waits, max_waits);
        $display("  average %0.3f wait states per access", total_waits * 1.0 / n_cycles);
        $display("");
        $display("  VERDICT: %0d wait state%s must be designed for.",
                 max_waits, (max_waits == 1) ? "" : "s");
        $display("");
        $finish;
    end

    initial begin #2_000_000; $display("GLOBAL TIMEOUT"); $finish; end

endmodule
