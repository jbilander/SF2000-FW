`timescale 1ns/1ps
//=============================================================================
// tb_fastmem_dma.v -- fastmem_zii against a REAL SDRAM, CPU and DMA both
//=============================================================================
//
// WHY THIS EXISTS
//
// tb_fastmem_strap.v ties ack low, rdata to zero and sdram_ready high. That
// is right for what it tests (the strap decode and autoconfig isolation) but
// it means fm_req_now can fire and bstate NEVER LEAVES B_IDLE, because
// nothing ever acknowledges. fm_dtack_n therefore never asserts either.
//
// The consequence was measured, not guessed. Of four mutants planted in the
// DMA work, that bench caught exactly one:
//
//   caught    DMA cycles allowed to reach autoconfig          (4 failures)
//   SURVIVED  cfgout edge detector clocked on either /AS
//   SURVIVED  B_DONE frees on the CPU's /AS instead of cyc_n
//   SURVIVED  fm_ack_dma ignores dma_n
//
// RE-RUN AGAINST THIS BENCH:
//
//   B_DONE frees on as_n only        CAUGHT, 3 of 82 checks fail
//   fm_ack_dma ignores dma_n         CAUGHT, 23 of 82 checks fail
//   cfgout clocked on either /AS     survives -- AND IS NOT A DEFECT
//
// That last one is worth writing down rather than leaving as an open gap.
// as_rise has exactly one use in the whole module, `cfgout_n <= ~shutup`,
// and shutup is only ever written inside the autoconfig register-write
// block, which a DMA cycle cannot reach (that is the mutant the strap bench
// already catches). So clocking the edge detector on either strobe writes
// the same value more often and changes nothing observable. There is no bug
// to find there, which is why no test finds one. The first mutation attempt
// also looked like it survived for a more boring reason -- it still gated on
// ~as_n_q, so it could never pulse during a DMA cycle at all. Both versions
// were tried.
//
// All three survivors need a cycle to actually complete to be observable.
// This bench puts the real sdram_ctrl and the timing-checking memory model
// behind fastmem so cycles finish, data lands, and the survivors are
// reachable. It is the difference between "timing closed" and "DMA works".
//
// WHAT IT MODELS
//
// The 24x grid, which is what the hardware runs: clk_sys at 171.818182 MHz
// (5.820106 ns), clk_cap at 240 degrees, and the memory's own clock at 90
// degrees -- the PLL's c0 is +450, which is 90 plus a whole period, and 90
// is what the phase relationship reduces to. Driving the model from the
// controller's sdram_clk instead would put both edges together and silently
// test a relationship the board does not have.
//
// Note this is the OPPOSITE configuration to tb_sdram_sf2000.v, which is
// deliberately pinned to the old 12x / CL2 set. Both are wanted: that one
// guards the legacy config, this one is the shipping one.
//
// BUILD -- see sim/run_fastmem_dma.sh. (The command is in the script and not
// in this comment because a line beginning "// verilator" is read as a
// pragma, and the build line starts with the tool's own name.)
//=============================================================================

module tb_fastmem_dma;

    //------------------------------------------------------------------ clocks
    localparam real PERIOD = 5.820106;          // 171.818182 MHz, NTSC 24x
    localparam real HALF   = PERIOD / 2.0;

    reg clk = 1'b0;
    always #(HALF) clk = ~clk;

    // PHASES ARE TAKEN FROM tb_dtack.v, WHICH ALREADY SOLVED THIS.
    //
    // The real parts are CLK_SDRAM at 450.00 deg (7275 ps, 70 taps) and the
    // capture clock at 237.86 deg (3845 ps, 37 taps). Those are the numbers
    // the PLL is programmed with -- but a testbench drives the SDRAM pins
    // with ZERO delay from the launch edge, where the board has t_co of about
    // 5 ns. So t_co has to be compressed out of both phases, or the geometry
    // is wrong in two ways at once: every command misses tIS, and the read
    // round trip comes back a cycle short of what RD_PIPE=2 expects.
    //
    // Both symptoms showed up here before I looked at tb_dtack: 204 tIS
    // violations, and read data that had already been overwritten in rdata by
    // the time ack arrived. tb_dtack's comment says the same thing happened
    // there -- "Leaving it in violated tIS on every command, which is what
    // caught it." Using anything else here means re-deriving a result the
    // repo already has, and getting it wrong on the way.
    localparam real PHIC = 3.003;       // capture clock, t_co removed
    localparam real PHI  = 2.275;       // SDRAM device clock, t_co removed

    reg clk_cap = 1'b0;
    initial begin
        #(PHIC);
        forever #(HALF) clk_cap = ~clk_cap;
    end

    reg sclk_dev = 1'b0;
    initial begin
        #(PHI);
        forever #(HALF) sclk_dev = ~sclk_dev;
    end

    //--------------------------------------------------------------- Amiga bus
    reg         reset  = 1'b1;
    reg  [3:0]  ramsz_n = 4'b1111;      // all open = 8 MB
    reg         cfgin_n = 1'b0;         // we are first in the chain
    reg         as_n   = 1'b1;
    reg         dma_n  = 1'b1;
    reg         uds_n  = 1'b1;
    reg         lds_n  = 1'b1;
    reg         rw     = 1'b1;
    reg  [23:1] a      = 23'h000000;
    reg  [15:0] d_in   = 16'h0000;

    wire        fm_sel_addr, fm_space, fm_ack_dma;
    wire [15:0] fm_dout;
    wire        fm_dtack_n, cfgout_n;
    wire        fm_ac_access, fm_ac_oe, fm_ac_dtack_n;
    wire [3:0]  fm_ac_dout;

    wire        fm_req, fm_we, fm_wr_valid;
    wire [23:0] fm_addr;
    wire [15:0] fm_wdata;
    wire [1:0]  fm_byte_en;

    wire        sd_ack, sd_ready;
    wire [15:0] sd_rdata;

    fastmem_zii #(
        .MFG_ID(16'h144A), .PROD_ID(8'd14), .SERIAL(32'd0)
    ) fm (
        .clk(clk), .reset(reset), .ramsz_n(ramsz_n),
        .cfgin_n(cfgin_n), .as_n(as_n), .dma_n(dma_n),
        .uds_n(uds_n), .lds_n(lds_n), .rw(rw), .a(a), .d_in(d_in),
        .fm_sel_addr(fm_sel_addr), .fm_space(fm_space),
        .fm_ack_dma(fm_ack_dma),
        .fm_dout(fm_dout), .fm_dtack_n(fm_dtack_n), .cfgout_n(cfgout_n),
        .fm_ac_access(fm_ac_access), .fm_ac_dout(fm_ac_dout),
        .fm_ac_oe(fm_ac_oe), .fm_ac_dtack_n(fm_ac_dtack_n),
        .req(fm_req), .we(fm_we), .saddr(fm_addr), .wdata(fm_wdata),
        .byte_en(fm_byte_en), .wr_valid(fm_wr_valid),
        .ack(sd_ack), .rdata(sd_rdata), .sdram_ready(sd_ready),
        .maprom_load(1'b0), .maprom_active(1'b0),
        // OVL is inert here: with maprom_active low the window never answers.
        // tb_fastmem_maprom is where the overlay is actually exercised.
        .rst_amiga(1'b0)
    );

    //----------------------------------------------------- controller + memory
    wire [12:0] sa;
    wire [1:0]  sba, sdqm;
    wire [15:0] dq;
    wire        sclk, scke, scs, sras, scas, swe;

    // Parameters left at their defaults, which ARE the 24x / CL3 shipping set
    // (CLK_HZ 171818182, T_RCD 3, T_RP 3, T_RAS 7, T_RFC 10, CAS_LAT 3,
    // RD_PIPE 2, ROW_BITS 12). Only the power-up wait is shortened.
    // RD_PIPE IS 1 HERE AND 2 ON THE BOARD, AND THAT IS NOT A FUDGE.
    //
    // PHI and PHIC above have t_co (about 5.0 ns) compressed out of them,
    // because this bench drives the SDRAM pins with zero delay where the
    // board has a real output buffer. 5.0 ns is 0.86 of a 5.820 ns period,
    // so removing it removes very nearly one pipeline stage from the read
    // round trip. The phases and the pipe depth have to be compressed
    // together or the controller is being asked to expect data a cycle after
    // it arrives, which is exactly what happens with 2:
    //
    //      RD_PIPE=2 (shipping, uncompressed)  read returns 0000
    //      RD_PIPE=1 (this bench, compressed)  read returns the written word
    //
    // CONSEQUENCE WORTH KNOWING: this bench therefore does NOT verify that
    // RD_PIPE=2 is the right value for the hardware. That still rests on the
    // round-trip arithmetic in SF2000.sdc ("clock-to-pin 5.156 + tAC + pad-
    // to-register", hence -setup 3) and on nothing else. No simulation
    // anywhere checks it: tb_sdram_sf2000.v checks read DATA but only at
    // 12x / CL2, and tb_dtack.v runs at 24x / CL3 but only counts wait
    // states and never compares a value. If RD_PIPE is off by one on real
    // silicon every fast RAM read returns the previous word, which on a
    // bring-up bench looks like bad memory rather than like a pipe depth.
    sdram_ctrl #(
        .T_INIT_US (1),
        .T_REFI    (2660),
        .RD_PIPE   (1)
    ) u_sdram (
        .clk(clk), .clk_cap(clk_cap), .reset(reset),
        .req(fm_req), .we(fm_we), .wr_valid(fm_wr_valid), .addr(fm_addr),
        .wdata(fm_wdata), .byte_en(fm_byte_en),
        .ack(sd_ack), .ack_early(), .rdata(sd_rdata), .rdata_live(),
        .ready(sd_ready),
        .sdram_a(sa), .sdram_ba(sba), .sdram_dq(dq), .sdram_dqm(sdqm),
        .sdram_clk(sclk), .sdram_cke(scke), .sdram_cs_n(scs),
        .sdram_ras_n(sras), .sdram_cas_n(scas), .sdram_we_n(swe)
    );

    // Parameters identical to tb_dtack.v's, which is the only other bench
    // that runs this controller at 24x / CL3. Divergence between the two
    // would mean one of them is testing a part that does not exist.
    sdram_model_checked #(
        .CAS_LAT  (3),
        .T_RCD_NS (15.0), .T_RP_NS  (15.0), .T_RAS_NS (38.0),
        .T_RC_NS  (55.0), .T_RFC_NS (55.0), .T_RRD_NS (10.0),
        .T_WR_NS  (12.0), .T_AC_NS  (4.8),  .T_REFI_NS(15625.0)
    ) mem (
        .clk(sclk_dev), .cke(scke), .cs_n(scs), .ras_n(sras), .cas_n(scas),
        .we_n(swe), .a(sa), .ba(sba), .dq(dq), .dqm(sdqm)
    );

    //-------------------------------------------------------------- bookkeeping
    integer errors = 0, checks = 0;
    integer timeouts = 0;

    task chk(input cond, input [511:0] what);
        begin
            checks = checks + 1;
            if (!cond) begin
                $display("FAIL: %0s   (t=%0t)", what, $time);
                errors = errors + 1;
            end
        end
    endtask

    task chk_eq16(input [15:0] got, input [15:0] exp, input [511:0] what);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                $display("FAIL: %0s  expected %04h got %04h  (t=%0t)",
                         what, exp, got, $time);
                errors = errors + 1;
            end
        end
    endtask

    //------------------------------------------------------------------- cycles
    // The board is placed at $200000 by autoconfig below, so a CPU address of
    // $200000 + (word << 1) is word `word` of the array.
    localparam [23:1] BASE = 23'h100000;        // $200000 >> 1

    task do_reset;
        begin
            reset = 1'b1; as_n = 1'b1; dma_n = 1'b1;
            uds_n = 1'b1; lds_n = 1'b1; rw = 1'b1;
            repeat (4) @(negedge clk);
            reset = 1'b0;
            repeat (2) @(negedge clk);
        end
    endtask

    task ac_write(input [7:0] regw, input [3:0] nib);
        begin
            @(negedge clk); a <= 23'h000000; a[8:1] <= regw; a[23:16] <= 8'hE8;
                            rw <= 1'b0; d_in <= {nib, 12'h000};
            @(negedge clk); as_n <= 1'b0;
            @(negedge clk); uds_n <= 1'b0; lds_n <= 1'b0;
            repeat (3) @(negedge clk);
            as_n <= 1'b1; uds_n <= 1'b1; lds_n <= 1'b1; rw <= 1'b1;
            repeat (2) @(negedge clk);
        end
    endtask

    // A memory cycle. `is_dma` picks which strobe falls: the CPU's /AS or a
    // Zorro master's. Everything else about the cycle is identical, which is
    // the point -- fastmem must serve both and must tell them apart only
    // where it matters (autoconfig, and which DTACK pin answers).
    integer wait_n;

    task bus_cycle(input is_dma, input is_write, input [23:1] wa,
                   input [15:0] wd, input [1:0] ben, output [15:0] rd);
        begin
            @(negedge clk);
            a    <= wa;
            rw   <= ~is_write;
            d_in <= wd;
            @(negedge clk);
            if (is_dma) dma_n <= 1'b0; else as_n <= 1'b0;
            @(negedge clk);
            uds_n <= ~ben[1];
            lds_n <= ~ben[0];

            // Wait for the acknowledge, with a bound. A row miss plus a
            // refresh collision is the worst case and is nowhere near 200.
            wait_n = 0;
            while (fm_dtack_n !== 1'b0 && wait_n < 200) begin
                @(negedge clk);
                wait_n = wait_n + 1;
            end
            if (wait_n >= 200) begin
                $display("FAIL: cycle timed out (dma=%0d write=%0d addr=%06h) t=%0t",
                         is_dma, is_write, {wa, 1'b0}, $time);
                errors   = errors + 1;
                timeouts = timeouts + 1;
            end

            rd = fm_dout;

            // While a CPU cycle is being acknowledged, fm_ack_dma must stay
            // low: it is what drives DTACK_MB on the motherboard, and that
            // pin sits in U6's never-isolated bank. Driving it during a CPU
            // cycle would fight the motherboard. (Mutant: fm_ack_dma ignores
            // dma_n -- this is the check that catches it.)
            if (!is_dma)
                chk(fm_ack_dma === 1'b0,
                    "fm_ack_dma stays low during a CPU cycle");
            else
                chk(fm_ack_dma === 1'b1,
                    "fm_ack_dma asserts during a DMA cycle");

            // HOLD THE STROBES, do not drop them the moment DTACK arrives.
            // wr_valid is ~ds_n, and the controller deliberately defers the
            // WRITE command until wr_valid so the SDRAM activate can overlap
            // the 68000 asserting DS a CPU period after AS. Releasing DS one
            // SDRAM clock after DTACK withdraws wr_valid before the command
            // is issued and the write is silently abandoned -- which is what
            // made every read in the first run of this bench return 0000.
            //
            // A real 68000 samples DTACK at the end of S4 and negates the
            // strobes at the start of S7, about 1.5 CPU clocks later. One CPU
            // clock is four SDRAM clocks here, so six is the realistic figure.
            repeat (6) @(negedge clk);
            if (is_dma) dma_n <= 1'b1; else as_n <= 1'b1;
            uds_n <= 1'b1; lds_n <= 1'b1; rw <= 1'b1;
            repeat (3) @(negedge clk);
        end
    endtask

    reg [15:0] got;

    task cpu_write(input [23:1] wa, input [15:0] wd);
        begin bus_cycle(1'b0, 1'b1, wa, wd, 2'b11, got); end
    endtask
    task cpu_read(input [23:1] wa);
        begin bus_cycle(1'b0, 1'b0, wa, 16'h0000, 2'b11, got); end
    endtask
    task dma_write(input [23:1] wa, input [15:0] wd);
        begin bus_cycle(1'b1, 1'b1, wa, wd, 2'b11, got); end
    endtask
    task dma_read(input [23:1] wa);
        begin bus_cycle(1'b1, 1'b0, wa, 16'h0000, 2'b11, got); end
    endtask

    //---------------------------------------------------------------- the tests
    reg cfgout_before;
    integer i;

    initial begin
        do_reset;

        // The controller's power-up sequence has to finish before anything
        // will be acknowledged.
        wait_n = 0;
        while (sd_ready !== 1'b1 && wait_n < 100000) begin
            @(negedge clk);
            wait_n = wait_n + 1;
        end
        chk(sd_ready === 1'b1, "SDRAM controller reaches ready");

        // --- autoconfig: take the 8 MB offer and place it at $200000 -------
        chk(cfgout_n === 1'b1, "CFGOUT held before configuration");
        ac_write(8'h24, 4'h2);
        chk(cfgout_n === 1'b0, "CFGOUT passes on after configuration");
        // addr_match is a BITMAP OF OWNED 1 MB SLOTS in $2..$9, not a base
        // address byte. An 8 MB board that accepts the offer owns all eight,
        // so the value is FF, not 20. (First version of this bench checked 20
        // and "failed" against perfectly correct hardware.)
        chk(fm.addr_match == 8'hFF, "8 MB board owns all eight slots");

        // --- CPU round trip, same row --------------------------------------
        cpu_write(BASE + 23'h000000, 16'hA5A5);
        cpu_write(BASE + 23'h000001, 16'h5A5A);
        cpu_read (BASE + 23'h000000); chk_eq16(got, 16'hA5A5, "CPU read back word 0");
        cpu_read (BASE + 23'h000001); chk_eq16(got, 16'h5A5A, "CPU read back word 1");

        // --- CPU round trip across a row boundary --------------------------
        cpu_write(BASE + 23'h001000, 16'hDEAD);
        cpu_write(BASE + 23'h002000, 16'hBEEF);
        cpu_read (BASE + 23'h001000); chk_eq16(got, 16'hDEAD, "CPU row-miss read A");
        cpu_read (BASE + 23'h002000); chk_eq16(got, 16'hBEEF, "CPU row-miss read B");
        cpu_read (BASE + 23'h000000); chk_eq16(got, 16'hA5A5, "word 0 survived row churn");

        // --- THE POINT OF THIS BENCH: DMA actually moves data --------------
        // A Zorro master writes our fast RAM; the CPU must see it.
        dma_write(BASE + 23'h000010, 16'h1234);
        cpu_read (BASE + 23'h000010); chk_eq16(got, 16'h1234, "CPU sees a DMA write");

        // The CPU writes; a master must read the same thing back.
        cpu_write(BASE + 23'h000011, 16'h89AB);
        dma_read (BASE + 23'h000011); chk_eq16(got, 16'h89AB, "DMA sees a CPU write");

        // Master to master, with no CPU cycle in between.
        dma_write(BASE + 23'h000012, 16'hCAFE);
        dma_read (BASE + 23'h000012); chk_eq16(got, 16'hCAFE, "DMA reads its own write");

        // --- back-to-back DMA, no CPU cycle to rescue the state machine ----
        // If B_DONE waits on the CPU's /AS rather than on cyc_n, the bridge
        // never leaves B_DONE after a DMA cycle, because the CPU's /AS was
        // high the whole time and never rises. The second cycle then hangs.
        // (Mutant: B_DONE frees on as_n only.)
        for (i = 0; i < 6; i = i + 1)
            dma_write(BASE + 23'h000020 + i[22:0], 16'h0100 + i[15:0]);
        for (i = 0; i < 6; i = i + 1) begin
            dma_read(BASE + 23'h000020 + i[22:0]);
            chk_eq16(got, 16'h0100 + i[15:0], "back-to-back DMA read");
        end

        // --- DMA must not disturb autoconfig -------------------------------
        // A configured board holds CFGOUT low. The edge detector that drives
        // it keys off the CPU's /AS alone; if it is clocked on either strobe,
        // a run of DMA cycles can make it twitch. (Mutant: cfgout on either.)
        cfgout_before = cfgout_n;
        for (i = 0; i < 4; i = i + 1)
            dma_write(BASE + 23'h000030 + i[22:0], 16'hFFFF);
        chk(cfgout_n === cfgout_before, "CFGOUT unmoved by DMA traffic");
        chk(fm.addr_match == 8'hFF, "slot ownership unmoved by DMA traffic");

        // --- byte lanes, both directions -----------------------------------
        cpu_write(BASE + 23'h000040, 16'h0000);
        bus_cycle(1'b0, 1'b1, BASE + 23'h000040, 16'hAA55, 2'b10, got); // UDS only
        cpu_read (BASE + 23'h000040); chk_eq16(got, 16'hAA00, "CPU upper-byte write");

        bus_cycle(1'b1, 1'b1, BASE + 23'h000040, 16'hAA55, 2'b01, got); // LDS only
        cpu_read (BASE + 23'h000040); chk_eq16(got, 16'hAA55, "DMA lower-byte write");

        // --- interleave, to catch any shared state between the two paths ---
        for (i = 0; i < 8; i = i + 1) begin
            if (i[0]) cpu_write(BASE + 23'h000050 + i[22:0], 16'hC000 + i[15:0]);
            else      dma_write(BASE + 23'h000050 + i[22:0], 16'hD000 + i[15:0]);
        end
        for (i = 0; i < 8; i = i + 1) begin
            if (i[0]) begin
                dma_read(BASE + 23'h000050 + i[22:0]);
                chk_eq16(got, 16'hC000 + i[15:0], "DMA reads CPU-written word");
            end else begin
                cpu_read(BASE + 23'h000050 + i[22:0]);
                chk_eq16(got, 16'hD000 + i[15:0], "CPU reads DMA-written word");
            end
        end

        //------------------------------------------------------------- verdict
        $display("");
        if (errors == 0)
            $display("ALL PASS  (%0d checks, 0 failures)", checks);
        else
            $display("FAILURES: %0d of %0d checks (%0d timeouts)",
                     errors, checks, timeouts);
        $finish;
    end

    // Nothing here should take anywhere near this long. If it does, the
    // bridge has hung and the per-cycle bound above did not catch it.
    initial begin
        #2_000_000;
        $display("FAILURES: global timeout -- the bench itself hung");
        $finish;
    end

endmodule
