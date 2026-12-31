`timescale 1ns/1ps
`default_nettype none
//
// tb_sdram_sf2000.v -- SDRAM controller regression for the SF2000 rev 3A.
//
// Runs sdram_ctrl against the timing-enforcing model at the SF2000's real
// grid frequency and the real part (AS4C16M16SA-6), and reports access
// latency in CPU clocks as well as SDRAM clocks, because the question that
// decides the design is not "does it work" but "does a row hit land inside
// the 68000's DTACK window".
//
// Build variants:
//   (default)  PAL  85.125 MHz, 256 Mbit, ROW_BITS=13
//   -DNTSC     NTSC 85.909 MHz
//   -DROW12    128 Mbit AS4C8M16SA, ROW_BITS=12
//   -DGRADE7   the -7 speed grade in the model instead of -6
//
module tb_sdram_sf2000;

    // ---- grid selection --------------------------------------------------
    //
    // CFG24X selects the SHIPPING configuration: 24x / CL3 / RD_PIPE 2, with
    // the board's real I/O delays modelled. Without it this stays the 12x /
    // CL2 regression it has always been. See the long note by the delay
    // constants below for why the delays have to be here and cannot simply be
    // compressed out as tb_dtack.v and tb_fastmem_dma.v do.
`ifdef CFG24X
 `ifdef NTSC
    localparam real    HALF   = 2.910053;   // 171.818182 MHz = 24 x 7.159091
    localparam real    PERIOD = 5.820106;
    localparam integer CLK_HZ = 171_818_182;
 `else
    localparam real    HALF   = 2.936833;   // 170.250960 MHz = 24 x 7.093790
    localparam real    PERIOD = 5.873665;
    localparam integer CLK_HZ = 170_250_960;
 `endif
`else
`ifdef NTSC
    localparam real    HALF   = 5.820106;   // 85.909091 MHz = 12 x 7.159091
    localparam real    PERIOD = 11.640212;
    localparam integer CLK_HZ = 85_909_091;
`else
    localparam real    HALF   = 5.873665;   // 85.125480 MHz = 12 x 7.093790
    localparam real    PERIOD = 11.747330;
    localparam integer CLK_HZ = 85_125_480;
`endif
`endif

`ifdef ROW12
    localparam integer ROW_BITS = 12;       // 128 Mbit AS4C8M16SA
    localparam integer MAX_ROW  = 4095;
    // 4096 rows in 64 ms -> one row every 15.625 us. The MODEL has to be told
    // this: its default is 7812.5, the 8192-row figure, and leaving it there
    // made all four PAL runs report "refresh interval exceeded 2x tREFI"
    // against a guard that was half the size it should be. The design was
    // never wrong -- main_top runs ROW_BITS=12 with the default T_REFI 2660,
    // which is 15.5 us and correct for 4096 rows. tb_dtack.v passes 15625.0
    // for the same reason.
    localparam real    MODEL_REFI_NS = 15625.0;
    localparam integer CTRL_T_REFI_24X = 2660;   // 2660 x 5.82 ns = 15.5 us
`else
    localparam integer ROW_BITS = 13;       // 256 Mbit AS4C16M16SA
    localparam integer MAX_ROW  = 8191;
    // 8192 rows in the same 64 ms, so everything halves.
    localparam real    MODEL_REFI_NS = 7812.5;
    localparam integer CTRL_T_REFI_24X = 1330;
`endif

`ifdef GRADE7
    localparam real T_RCD_NS = 21.0, T_RP_NS = 21.0, T_RFC_NS = 63.0;
 `ifdef CFG24X
    localparam real T_AC_DEF = 5.4;    // the CL=3 figure for the -7
 `else
    localparam real T_AC_DEF = 6.0;    // CL=2. 5.4 is the CL=3 figure.
 `endif
`else
    localparam real T_RCD_NS = 18.0, T_RP_NS = 18.0, T_RFC_NS = 60.0;
 `ifdef CFG24X
    localparam real T_AC_DEF = 5.0;    // the CL=3 figure for the -6
 `else
    localparam real T_AC_DEF = 6.0;    // CL=2. 5.0 is the CL=3 figure.
 `endif
`endif
// Override to sweep the read data eye: -DT_AC_OVERRIDE=7.5 etc.
`ifdef T_AC_OVERRIDE
    localparam real T_AC_NS = `T_AC_OVERRIDE;
`else
    localparam real T_AC_NS = T_AC_DEF;
`endif

    // The 68SEC000 runs on the 6x tap, exactly half the SDRAM clock.
    localparam real CPU_PERIOD = PERIOD * 2.0;
    // fastram.v's note: the 68000 samples DTACK at the end of S4, about 1.5
    // CPU clocks after /AS falls. That is the budget an access must fit in to
    // cost no wait state.
    localparam real DTACK_NS = CPU_PERIOD * 1.5;

    // ---- DUT wiring ------------------------------------------------------
    reg         clk = 0;
    always #(HALF) clk = ~clk;

`ifdef CFG24X
    // ---- 24x: the board's I/O delays are MODELLED, not compressed out ----
    //
    // tb_dtack.v and tb_fastmem_dma.v both subtract t_co from the clock
    // phases, because they drive the SDRAM pins with zero delay. That is a
    // fair simplification for what those benches measure, but it has one
    // consequence: having removed roughly one period of flight time, they
    // must also drop a pipeline stage, so they run RD_PIPE=1 and CANNOT say
    // whether the shipping RD_PIPE=2 is right.
    //
    // Nothing else could say either. This bench checked read DATA but only at
    // 12x / CL2; tb_dtack runs 24x / CL3 but only counts wait states and
    // never compares a value. So RD_PIPE=2 rested entirely on arithmetic in
    // SF2000.sdc. If it is off by one, every fast RAM read returns the
    // PREVIOUS word, which during bring-up looks like faulty memory rather
    // than like a pipe depth, and would cost days.
    //
    // The three delays below are the SDC's own figures, from the multicycle
    // justification next to set_multicycle_path:
    //
    //   WRITE  "the data needs 5.428 ns to reach the pin", against a memory
    //          clock edge "7.275 ns after it" -> 1.847 ns of setup, which is
    //          what clears tIS of 1.5 ns.
    //   READ   "clock-to-pin 5.156 + tAC + pad-to-register 1.708 = 12.9 ns,
    //          i.e. 2.21 periods, so the capture is three edges away."
    //
    // Model those and RD_PIPE=2 is testable here with real data compares.
    // MEASURED, not estimated. These come straight out of the split timing
    // reports for the 10M04SCU324I7G build, all referred to the clk_sys
    // launch edge at 0:
    //
    //   write report, path #1 (dq_oe -> DQ15):
    //       data reaches the pin at           7.295 ns
    //       latch edge + clock path at       11.824 ns   (7.275 + 4.549)
    //       => setup 4.529 ns, which is the reported +2.889 slack plus the
    //          1.5 ns tIS and the uncertainty. Self-consistent.
    //
    //   read report, path #1 (DQ9 -> rdata[9]):
    //       iExt, memory clock to FPGA pin    4.800 ns
    //       pad to capture register           1.666 ns
    // A PLL phase scales with the period; a routing delay does not. Mixing
    // the two up is what put a tIS violation into all four PAL runs and none
    // of the NTSC ones: 11.824 is 450 degrees OF THE NTSC PERIOD plus the
    // clock's 4.549 ns trip to the pin, and PAL's period is 53 ps longer.
    localparam real T_CLK_PIN =  4.549; // PLL c0 output -> CLK_SDRAM pin
    localparam real PHI_DEV   = PERIOD * 450.00 / 360.0 + T_CLK_PIN;
    localparam real PHI_CAP   = PERIOD * 237.86 / 360.0;
    localparam real T_CMD_PIN =  7.295; // command/address/write data -> pin
    localparam real T_DQ_BACK =  1.666; // memory pin -> capture register

    reg sclk_dev = 0;
    initial begin
        #(PHI_DEV);
        forever #(HALF) sclk_dev = ~sclk_dev;
    end
    reg clk_cap_r = 0;
    initial begin
        #(PHI_CAP);
        forever #(HALF) clk_cap_r = ~clk_cap_r;
    end
    wire clk_cap = clk_cap_r;
`else
    // ---- 12x: the original zero-delay arrangement, unchanged -------------
    // The clock the memory actually receives. On the board this is the PLL's
    // c0 at +218.57 degrees (7067 ps, 68 VCO taps), not an inversion of the
    // controller's clock -- see rtl/pll85.v. Override to sweep it:
    // -DPHASE_DEG=180 reproduces the old inversion, which is what every run
    // before timing closure tested, and 202.5 the first value that closed.
 `ifdef PHASE_DEG
    localparam real PHASE_DEG_V = `PHASE_DEG;
 `else
    localparam real PHASE_DEG_V = 218.57;
 `endif
    localparam real SHIFT = PERIOD * PHASE_DEG_V / 360.0;

    reg         sclk_dev = 0;
    initial begin
        #(SHIFT);
        forever #(HALF) sclk_dev = ~sclk_dev;
    end
    wire clk_cap = ~clk;
`endif

    reg         reset = 1, req = 0, we = 0, wr_valid = 0;
    reg  [23:0] addr  = 0;
    reg  [15:0] wdata = 0;
    reg  [1:0]  byte_en = 2'b11;

    wire        ack, ack_early, ready;
    wire [15:0] rdata, rdata_live;
    wire [12:0] sa;
    wire [1:0]  sba, sdqm;
    wire [15:0] dq;
    wire        sclk, scke, scs, sras, scas, swe;

    // The 12x / CL2 Alliance -6 configuration. These USED to be the module's
    // defaults; the defaults are now the 24x / CL3 ISSI J-5 set, so they have
    // to be passed explicitly here or this regression would quietly run a CL3
    // controller against the CL2 model below and prove nothing.
    sdram_ctrl #(
        .CLK_HZ    (CLK_HZ),
        .ROW_BITS  (ROW_BITS),
`ifdef CFG24X
        // THE SHIPPING SET. RD_PIPE 2 is the value under test here; it is the
        // only place it is exercised against real data compares.
        .CAS_LAT   (3),
        .RD_PIPE   (2),
        .T_RCD     (3),  .T_RP (3),  .T_RAS (7),  .T_RFC (10),
        .T_REFI    (CTRL_T_REFI_24X),
`else
        .CAS_LAT   (2),
        .RD_PIPE   (0),   // 12x: the whole round trip fits inside one period
        .T_RCD     (2),  .T_RP (2),  .T_RAS (5),  .T_RFC (6),
        .T_REFI    (640),
`endif
        .T_INIT_US (1)            // shorten the 100 us power-up for sim only
    ) dut (
        // At 12x clk_cap is ~clk, which reproduces the old
        // `always @(negedge clk)` capture exactly. At 24x it is the real
        // 237.86 degree phase.
        .clk(clk), .clk_cap(clk_cap), .reset(reset),
        .req(req), .we(we), .wr_valid(wr_valid), .addr(addr),
        .wdata(wdata), .byte_en(byte_en),
        .ack(ack), .ack_early(ack_early),
        .rdata(rdata), .rdata_live(rdata_live), .ready(ready),
        .sdram_a(sa), .sdram_ba(sba), .sdram_dq(dq), .sdram_dqm(sdqm),
        .sdram_clk(sclk), .sdram_cke(scke), .sdram_cs_n(scs),
        .sdram_ras_n(sras), .sdram_cas_n(scas), .sdram_we_n(swe)
    );

`ifdef CFG24X
    // The memory sits behind the board's flight time, not on the FPGA's pins.
    // Commands, address, DQM and write data all take T_CMD_PIN to arrive;
    // read data takes T_DQ_BACK to come home. Direction on DQ is taken from
    // the controller's own output enable, so the two drivers never overlap.
    // TRANSPORT DELAY, NOT INERTIAL -- and this is the whole trick.
    //
    // `assign #(T) y = x;` is INERTIAL: any pulse narrower than T is filtered
    // out completely. An SDRAM command is one clock wide, 5.820 ns, and
    // T_CMD_PIN is 7.295 ns, so with a continuous assignment EVERY command
    // vanished on the way to the memory and the model reported
    // "0 ACT, 0 RD, 0 WR, 0 refreshes" while the controller happily believed
    // it had initialised. A narrower delay only half-fixes it: at 5.428 ns
    // the one-clock pulses just squeeze through and anything shorter still
    // does not.
    //
    // An intra-assignment nonblocking delay schedules each event
    // independently instead, which is transport behaviour and is what a PCB
    // trace actually does. Verilator 5.54 honours both forms under --binary;
    // only one of them is right here.
    reg [12:0] m_a   = 13'h0000;
    reg [1:0]  m_ba  = 2'b00;
    reg [1:0]  m_dqm = 2'b11;
    reg        m_cke = 1'b0;
    reg        m_cs  = 1'b1;    // idle state is NOP: /CS high
    reg        m_ras = 1'b1;
    reg        m_cas = 1'b1;
    reg        m_we  = 1'b1;
    always @(sa)   m_a   <= #(T_CMD_PIN) sa;
    always @(sba)  m_ba  <= #(T_CMD_PIN) sba;
    always @(sdqm) m_dqm <= #(T_CMD_PIN) sdqm;
    always @(scke) m_cke <= #(T_CMD_PIN) scke;
    always @(scs)  m_cs  <= #(T_CMD_PIN) scs;
    always @(sras) m_ras <= #(T_CMD_PIN) sras;
    always @(scas) m_cas <= #(T_CMD_PIN) scas;
    always @(swe)  m_we  <= #(T_CMD_PIN) swe;

    // DQ, both directions. Direction comes from the controller's own output
    // enable so the two drivers can never overlap: the return path is held
    // at Z whenever the FPGA is driving.
    reg [15:0] dq_out_d = 16'h0000;
    reg        dq_oe_d  = 1'b0;
    always @(dut.dq_out) dq_out_d <= #(T_CMD_PIN) dut.dq_out;
    always @(dut.dq_oe)  dq_oe_d  <= #(T_CMD_PIN) dut.dq_oe;

    wire [15:0] dq_mem = dq_oe_d ? dq_out_d : 16'hzzzz;

    reg [15:0] dq_back = 16'hzzzz;
    always @(dq_mem) dq_back <= #(T_DQ_BACK) dq_mem;
    assign dq = dut.dq_oe ? 16'hzzzz : dq_back;

    sdram_model_checked #(
        .CAS_LAT  (3),
        .T_RCD_NS (T_RCD_NS),
        .T_RP_NS  (T_RP_NS),
        .T_RFC_NS (T_RFC_NS),
        .T_AC_NS  (T_AC_NS),
        .T_REFI_NS(MODEL_REFI_NS)
    ) sdram (
        .clk(sclk_dev), .cke(m_cke), .cs_n(m_cs), .ras_n(m_ras),
        .cas_n(m_cas), .we_n(m_we), .a(m_a), .ba(m_ba), .dq(dq_mem),
        .dqm(m_dqm)
    );
`else
    sdram_model_checked #(
        .CAS_LAT  (2),
        .T_RCD_NS (T_RCD_NS),
        .T_RP_NS  (T_RP_NS),
        .T_RFC_NS (T_RFC_NS),
        .T_AC_NS  (T_AC_NS)
    ) sdram (
        // sclk_dev, not sclk: the memory's rising edge falls 202.5 degrees
        // after the controller's launch edge on this board. Clocking the model
        // from the controller's own sdram_clk would put both edges together and
        // silently test a phase relationship the hardware does not have. sclk
        // stays connected for waveform viewing only.
        .clk(sclk_dev), .cke(scke), .cs_n(scs), .ras_n(sras), .cas_n(scas),
        .we_n(swe), .a(sa), .ba(sba), .dq(dq), .dqm(sdqm)
    );
`endif

    // ---- bookkeeping -----------------------------------------------------
    integer errors = 0, cnt = 0, t0, lat;
    reg [15:0] d;
    always @(posedge clk) cnt <= cnt + 1;

    task chk(input cond, input [1023:0] what);
        begin
            if (cond) $display("  PASS  %0s", what);
            else begin $display("  FAIL  %0s", what); errors = errors + 1; end
        end
    endtask

    // Build a word address from row/bank/col, independent of ROW_BITS.
    function [23:0] ad(input integer r, input integer b, input integer c);
        ad = (r << 11) | (b << 9) | c;
    endfunction

    // One access. Mirrors the 68000: address and direction valid at /AS,
    // write data a little later, so wr_valid rises after data_delay clocks.
    task acc(input dwe, input [23:0] a, input [15:0] wd, input [1:0] be,
             input integer data_delay);
        integer i;
        begin
            @(negedge clk); while (ack) @(negedge clk);
            addr <= a; we <= dwe; req <= 1'b1; t0 = cnt;
            if (dwe) begin
                wdata <= 16'hxxxx; byte_en <= 2'bxx; wr_valid <= 1'b0;
                for (i = 0; i < data_delay; i = i + 1) @(negedge clk);
                wdata <= wd; byte_en <= be; wr_valid <= 1'b1;
            end else begin
                wdata <= 16'hxxxx; byte_en <= be; wr_valid <= 1'b0;
            end
            @(posedge clk); while (!ack) @(posedge clk);
            lat = cnt - t0; d = rdata;
            @(negedge clk); req <= 1'b0; we <= 1'b0; wr_valid <= 1'b0;
            repeat (2) @(negedge clk);
        end
    endtask

    task wr(input [23:0] a, input [15:0] v);
        begin acc(1, a, v, 2'b11, 0); end
    endtask
    task rd(input [23:0] a);
        begin acc(0, a, 16'h0, 2'b11, 0); end
    endtask

    integer Lmiss, Lhit, Lchg, Lbank, Lwrite;
    integer r;

    initial begin
        $display("");
        $display("=== SF2000 rev 3A SDRAM regression ============================");
        $display("  grid      %0d Hz  (period %0.3f ns)", CLK_HZ, PERIOD);
        $display("  CPU       %0.3f MHz (period %0.3f ns)", CLK_HZ/2.0e6, CPU_PERIOD);
        $display("  part      %0s  ROW_BITS=%0d  rows 0..%0d",
`ifdef ROW12
                 "AS4C8M16SA (128 Mbit)",
`else
                 "AS4C16M16SA (256 Mbit)",
`endif
                 ROW_BITS, MAX_ROW);
        $display("  model     tRCD %0.0f  tRP %0.0f  tRFC %0.0f ns  (%0s grade)",
                 T_RCD_NS, T_RP_NS, T_RFC_NS,
`ifdef GRADE7
                 "-7");
`else
                 "-6");
`endif
        $display("  DTACK budget: %0.2f ns (1.5 CPU clocks)", DTACK_NS);
        $display("");

        repeat (4) @(negedge clk);
        reset = 0;
        wait (ready);
        repeat (4) @(negedge clk);
        $display("-- init --");
        chk(1'b1, "controller reached ready");

        // ---------------- 1. latency profile --------------------------
        $display("-- latency profile --");
        wr(ad(5, 0, 10), 16'h1111);  Lmiss  = lat;   // bank closed: activate
        wr(ad(5, 0, 20), 16'h2222);  Lhit   = lat;   // same row, different col
        wr(ad(6, 0, 10), 16'h4444);  Lchg   = lat;   // different row, same bank
        wr(ad(7, 1, 10), 16'h8888);  Lbank  = lat;   // different bank, closed
        rd(ad(5, 0, 20));            Lwrite = lat;

        $display("    miss (bank closed)   %0d clk  %6.2f ns  %4.2f CPU clk",
                 Lmiss, Lmiss*PERIOD, Lmiss*PERIOD/CPU_PERIOD);
        $display("    HIT  (row open)      %0d clk  %6.2f ns  %4.2f CPU clk",
                 Lhit, Lhit*PERIOD, Lhit*PERIOD/CPU_PERIOD);
        $display("    row change           %0d clk  %6.2f ns  %4.2f CPU clk",
                 Lchg, Lchg*PERIOD, Lchg*PERIOD/CPU_PERIOD);
        $display("    other bank (closed)  %0d clk  %6.2f ns  %4.2f CPU clk",
                 Lbank, Lbank*PERIOD, Lbank*PERIOD/CPU_PERIOD);
        chk(Lhit < Lmiss, "row hit beats a miss");
        chk(Lhit < Lchg,  "row hit beats a row change");

        $display("-- DTACK verdict (budget %0.2f ns) --", DTACK_NS);
        $display("    row hit      %6.2f ns  -> %0s",
                 Lhit*PERIOD,
                 (Lhit*PERIOD <= DTACK_NS) ? "fits, NO wait state" : "needs a wait state");
        $display("    miss         %6.2f ns  -> %0s",
                 Lmiss*PERIOD,
                 (Lmiss*PERIOD <= DTACK_NS) ? "fits, NO wait state" : "needs a wait state");
        $display("    row change   %6.2f ns  -> %0s",
                 Lchg*PERIOD,
                 (Lchg*PERIOD <= DTACK_NS) ? "fits, NO wait state" : "needs a wait state");

        // ---------------- 2. data integrity ---------------------------
        $display("-- data integrity --");
        rd(ad(5, 0, 10)); chk(d === 16'h1111, "row5 col10 readback");
        rd(ad(5, 0, 20)); chk(d === 16'h2222, "row5 col20 readback");
        rd(ad(6, 0, 10)); chk(d === 16'h4444, "row6 col10 readback (row change)");
        rd(ad(7, 1, 10)); chk(d === 16'h8888, "bank1 readback");

        // all four banks hold distinct data simultaneously
        wr(ad(100, 0, 5), 16'hB0B0);
        wr(ad(200, 1, 5), 16'hB1B1);
        wr(ad(300, 2, 5), 16'hB2B2);
        wr(ad(400, 3, 5), 16'hB3B3);
        rd(ad(100, 0, 5)); chk(d === 16'hB0B0, "4 banks open at once: bank0");
        rd(ad(200, 1, 5)); chk(d === 16'hB1B1, "4 banks open at once: bank1");
        rd(ad(300, 2, 5)); chk(d === 16'hB2B2, "4 banks open at once: bank2");
        rd(ad(400, 3, 5)); chk(d === 16'hB3B3, "4 banks open at once: bank3");

        // ---------------- 3. full row address range -------------------
        // Exercises the top row bit, which is the one ROW_BITS switches.
        $display("-- row address range --");
        wr(ad(MAX_ROW,   0, 1), 16'hFEED);
        wr(ad(MAX_ROW-1, 0, 1), 16'hFACE);
        wr(ad(0,         0, 1), 16'h0001);
        rd(ad(MAX_ROW,   0, 1)); chk(d === 16'hFEED, "highest row");
        rd(ad(MAX_ROW-1, 0, 1)); chk(d === 16'hFACE, "highest row minus one");
        rd(ad(0,         0, 1)); chk(d === 16'h0001, "row 0 still intact");
        // The top row bit is the one ROW_BITS switches, so prove it is wired:
        // these two rows differ ONLY in that bit. If addr[] were decoded one
        // bit short they would alias onto each other and the second readback
        // would return the first value.
        wr(ad(MAX_ROW,     0, 2), 16'hAAAA);
        wr(ad(MAX_ROW >> 1, 0, 2), 16'h5555);
        rd(ad(MAX_ROW,     0, 2)); chk(d === 16'hAAAA, "top row bit: high row distinct");
        rd(ad(MAX_ROW >> 1, 0, 2)); chk(d === 16'h5555, "top row bit: half row distinct");

        // ---------------- 4. byte enables -----------------------------
        // The 68000 does byte writes via /UDS and /LDS -> UDQM/LDQM. Getting
        // this wrong corrupts the neighbouring byte, which is exactly the
        // SRAM-corruption class of bug rev 2B had.
        $display("-- byte enables --");
        wr(ad(8, 0, 0), 16'h0000);
        acc(1, ad(8, 0, 0), 16'hAA55, 2'b01, 0);   // lower byte only
        rd(ad(8, 0, 0)); chk(d === 16'h0055, "lower-byte write leaves upper alone");
        wr(ad(8, 0, 0), 16'h0000);
        acc(1, ad(8, 0, 0), 16'hAA55, 2'b10, 0);   // upper byte only
        rd(ad(8, 0, 0)); chk(d === 16'hAA00, "upper-byte write leaves lower alone");
        wr(ad(8, 0, 1), 16'h1234);
        acc(1, ad(8, 0, 0), 16'hFFFF, 2'b11, 0);
        rd(ad(8, 0, 1)); chk(d === 16'h1234, "neighbouring word untouched");

        // ---------------- 5. early write ------------------------------
        // Request at /AS, data later at /DS. The row activate must overlap
        // the CPU's data-drive delay, not start after it.
        $display("-- early write (data late by N clocks) --");
        for (r = 0; r <= 6; r = r + 2) begin
            acc(1, ad(9, 0, r), 16'hC000 | r[15:0], 2'b11, r);
            rd(ad(9, 0, r));
            chk(d === (16'hC000 | r[15:0]), "early write survives data delay");
        end

        // ---------------- 6. refresh ----------------------------------
        $display("-- refresh --");
        wr(ad(11, 0, 7), 16'hDEAD);
        repeat (3000) @(negedge clk);     // several refresh intervals
        rd(ad(11, 0, 7)); chk(d === 16'hDEAD, "data survives refresh");
        rd(ad(0, 0, 1));  chk(d === 16'h0001, "row 0 survives refresh");

        // ---------------- 7. sequential burst -------------------------
        // The common case: a code loop or a blitter-ish sweep down one row.
        $display("-- sequential run inside one row --");
        for (r = 0; r < 32; r = r + 1) wr(ad(12, 0, r), 16'h4000 | r[15:0]);
        for (r = 0; r < 32; r = r + 1) begin
            rd(ad(12, 0, r));
            if (d !== (16'h4000 | r[15:0])) begin
                $display("  FAIL  sequential word %0d = %h", r, d);
                errors = errors + 1;
            end
        end
        chk(1'b1, "32-word sequential run inside one row");

        // ---------------- done ----------------------------------------
        $display("");
        sdram.report;
        if (errors == 0) $display("== SF2000 SDRAM: ALL PASS ==");
        else             $display("== SF2000 SDRAM: %0d FAILURES ==", errors);
        $display("");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("  *** TIMEOUT -- controller stalled");
        $finish;
    end

endmodule
