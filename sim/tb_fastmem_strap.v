// ============================================================================
// tb_fastmem_strap.v  --  tests ONLY what the rev 3A port changed
//
// fastmem_zii's bridge FSM, slot bitmap and dense packing come unchanged from
// base64_gateware, where tb_fastmem.v, tb_fastmem_chain.v and
// tb_fastmem_fallback.v already exercise them against a real SDRAM model. What
// this port CHANGED is the size strap:
//
//   * units = popcount(ramsz_n), so closing any switch removes 2 MB
//   * first_offer -- the ladder starts at the strapped size, not always 8 MB
//   * split_req   -- 6 MB becomes a runtime 2M-then-4M pair, not a parameter
//   * board_en    -- 0 MB announces nothing and passes CFGIN through
//
// So this drives the autoconfig registers only and watches ac_state,
// size_code, addr_match and cfgout_n. No SDRAM is needed or instantiated;
// ack/rdata/sdram_ready are tied off, and no fast-RAM cycle is attempted.
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

module tb_fastmem_strap;

    reg clk = 1'b0;
    always #2.91 clk = ~clk;                     // 171.818 MHz

    reg        reset   = 1'b1;
    reg  [3:0] ramsz_n = 4'b1111;
    reg        cfgin_n = 1'b0;                   // we are first in the chain
    reg        dma_n   = 1'b1;                   // no Zorro master by default
    reg        as_n = 1'b1, uds_n = 1'b1, lds_n = 1'b1, rw = 1'b1;
    reg [23:1] a = 23'd0;
    reg [15:0] d_in = 16'd0;

    wire        fm_space, cfgout_n, fm_dtack_n, fm_ack_dma;
    wire [15:0] fm_dout;
    wire        fm_ac_access, fm_ac_oe, fm_ac_dtack_n;
    wire [3:0]  fm_ac_dout;
    wire        req, we, wr_valid;
    wire [23:0] saddr;
    wire [15:0] wdata;
    wire [1:0]  byte_en;

    fastmem_zii fm (
        .clk(clk), .reset(reset), .ramsz_n(ramsz_n),
        .cfgin_n(cfgin_n), .as_n(as_n), .dma_n(dma_n),
        .uds_n(uds_n), .lds_n(lds_n),
        .rw(rw), .a(a), .d_in(d_in),
        .fm_space(fm_space), .fm_dout(fm_dout), .fm_dtack_n(fm_dtack_n),
        .fm_ack_dma(fm_ack_dma),
        .cfgout_n(cfgout_n),
        .fm_ac_access(fm_ac_access), .fm_ac_dout(fm_ac_dout),
        .fm_ac_oe(fm_ac_oe), .fm_ac_dtack_n(fm_ac_dtack_n),
        .req(req), .we(we), .saddr(saddr), .wdata(wdata),
        .byte_en(byte_en), .wr_valid(wr_valid),
        .ack(1'b0), .rdata(16'd0),
        .sdram_ready(1'b1),
        .maprom_load(1'b0), .maprom_active(1'b0),
        // OVL is inert here: with maprom_active low the window never answers.
        // tb_fastmem_maprom is where the overlay is actually exercised.
        .rst_amiga(1'b0)
    );

    integer errors = 0, checks = 0;

    task chk(input cond, input [511:0] what);
        begin
            checks = checks + 1;
            if (!cond) begin
                $display("FAIL [ramsz_n=%b]: %0s", ramsz_n, what);
                errors = errors + 1;
            end
        end
    endtask

    // one autoconfig write cycle to register `regw` with `nib` on D15:12
    task ac_write(input [7:0] regw, input [3:0] nib);
        begin
            @(negedge clk); a[8:1] <= regw; a[23:16] <= 8'hE8;
                            rw <= 1'b0; d_in <= {nib, 12'h000};
            @(negedge clk); as_n <= 1'b0;
            @(negedge clk); uds_n <= 1'b0; lds_n <= 1'b0;
            repeat (3) @(negedge clk);
            as_n <= 1'b1; uds_n <= 1'b1; lds_n <= 1'b1; rw <= 1'b1;
            repeat (2) @(negedge clk);
        end
    endtask

    // Same as ac_write but as a DMA cycle: CPU /AS stays HIGH throughout and
    // dma_n goes low instead. Autoconfig must ignore it completely.
    task ac_write_dma(input [7:0] regw, input [3:0] nib);
        begin
            @(negedge clk); a[8:1] <= regw; a[23:16] <= 8'hE8;
                            rw <= 1'b0; d_in <= {nib, 12'h000};
            @(negedge clk); dma_n <= 1'b0;          // master asserts /AS, not the CPU
            @(negedge clk); uds_n <= 1'b0; lds_n <= 1'b0;
            repeat (3) @(negedge clk);
            dma_n <= 1'b1; uds_n <= 1'b1; lds_n <= 1'b1; rw <= 1'b1;
            repeat (2) @(negedge clk);
        end
    endtask

    task do_reset(input [3:0] rn);
        begin
            ramsz_n = rn; reset = 1'b1; dma_n = 1'b1;
            repeat (4) @(negedge clk);
            reset = 1'b0;
            repeat (2) @(negedge clk);
        end
    endtask

    localparam OFFER_8M = 3'd0, OFFER_4M = 3'd1, OFFER_2M = 3'd2,
               OFFER_1M = 3'd3, OFFER_S4 = 3'd4, DONE = 3'd5;

    integer s, k, want_units;
    reg [2:0] want_first;

    initial begin
        // ---- popcount and the starting rung, over all 16 settings ----------
        for (s = 0; s < 16; s = s + 1) begin
            do_reset(s[3:0]);
            want_units = s[0] + s[1] + s[2] + s[3];
            want_first = (want_units == 4) ? OFFER_8M
                       : (want_units == 3) ? OFFER_2M      // split, small half first
                       : (want_units == 2) ? OFFER_4M
                       : (want_units == 1) ? OFFER_2M
                       :                     DONE;
            chk(fm.units == want_units[2:0], "popcount: each closed switch removes 2 MB");
            chk(fm.ac_state == want_first,   "ladder starts at the strapped size");
            chk(fm.split_req == (want_units == 3), "only 6 MB is a split pair");
            chk(fm.configured == 1'b0,       "nothing configured out of reset");
        end

        // ---- the documented default ----------------------------------------
        do_reset(4'b1111);
        chk(fm.units == 3'd4 && fm.ac_state == OFFER_8M,
            "all switches OFF, or unfitted, is 8 MB");
        chk(fm.size_code == 4'b0000, "8 MB announces size code 0000");

        // ---- 0 MB announces nothing and does not stall the chain -----------
        do_reset(4'b0000);
        chk(fm.shutup == 1'b1, "0 MB comes up already shut up");
        chk(!fm_ac_access,     "0 MB never claims the autoconfig space");
        // a bus cycle must pass CFGIN through to CFGOUT
        @(negedge clk); as_n <= 1'b0; repeat (2) @(negedge clk);
        as_n <= 1'b1; repeat (2) @(negedge clk);
        chk(cfgout_n == 1'b0, "0 MB passes the autoconfig chain along");

        // ---- the shutup ladder from each starting rung ---------------------
        // 8 MB: 8 -> 4 -> 2 -> 1 -> done
        do_reset(4'b1111);
        ac_write(8'h26, 4'h0); chk(fm.ac_state == OFFER_4M, "8M refused -> 4M");
        ac_write(8'h26, 4'h0); chk(fm.ac_state == OFFER_2M, "4M refused -> 2M");
        ac_write(8'h26, 4'h0); chk(fm.ac_state == OFFER_1M, "2M refused -> 1M");
        ac_write(8'h26, 4'h0); chk(fm.ac_state == DONE && fm.shutup,
                                   "1M refused -> shut up");

        // 4 MB strap must never offer 8 MB
        do_reset(4'b1110);                      // one switch closed -> 6 MB
        chk(fm.ac_state == OFFER_2M, "6 MB strap opens at the 2 MB half");
        do_reset(4'b1100);                      // two closed -> 4 MB
        chk(fm.ac_state == OFFER_4M, "4 MB strap opens at 4 MB");
        chk(fm.size_code == 4'b0111, "4 MB announces size code 0111");
        ac_write(8'h26, 4'h0); chk(fm.ac_state == OFFER_2M, "4M strap falls to 2M");

        // 2 MB strap, no split
        do_reset(4'b1000);                      // three closed -> 2 MB
        chk(fm.ac_state == OFFER_2M && !fm.split_req, "2 MB strap, no split");
        chk(fm.size_code == 4'b0110, "2 MB announces size code 0110");
        ac_write(8'h24, 4'h2);                  // placed at $200000
        chk(fm.addr_match == 8'b00000011, "2 MB at region 2 owns slots 0-1");
        chk(fm.ac_state == DONE && fm.shutup,
            "2 MB strap stops after one board");

        // ---- 6 MB: the split pair, and it must be 2M THEN 4M ---------------
        do_reset(4'b1110);
        chk(fm.ac_state == OFFER_2M, "6 MB offers the 2 MB half first");
        ac_write(8'h24, 4'h2);                  // 2 MB placed at $200000
        chk(fm.addr_match == 8'b00000011, "split: 2 MB half owns slots 0-1");
        chk(fm.configured, "split: configured after the first half");
        chk(fm.ac_state == OFFER_S4, "split: now offers the 4 MB half");
        chk(fm.size_code == 4'b0111, "split: second half announces 4 MB");
        // The upstream bug: CFGOUT must stay HIGH between the halves. If it
        // drops here the board has passed the chain along and the 4 MB half
        // is never offered, so a 6 MB strap silently comes up as 2 MB.
        chk(cfgout_n == 1'b1, "split: CFGOUT held between the two halves");
        chk(fm_ac_access || as_n, "split: still claims autoconfig space");
        ac_write(8'h24, 4'h4);                  // 4 MB placed at $400000
        chk(fm.addr_match == 8'b00111111,
            "split: both halves owned, 6 of 8 slots");
        chk(fm.ac_state == DONE && fm.shutup, "split: done after both halves");

        // and a non-adjacent placement of the second half still works
        do_reset(4'b1110);
        ac_write(8'h24, 4'h2);                  // 2 MB at $200000  -> slots 0-1
        ac_write(8'h24, 4'h6);                  // 4 MB at $600000  -> slots 4-7
        chk(fm.addr_match == 8'b11110011,
            "split halves need not be adjacent");

        // ---- A DMA CYCLE MUST NEVER REACH AUTOCONFIG ----------------------
        // A Zorro master has no business in $E8xxxx. If a DMA cycle could reach
        // the ladder it could shut the board up or reassign its base mid
        // session, and the memory would vanish under a running OS. The memory
        // window answers either cycle; autoconfig answers the CPU alone.
        do_reset(4'b1111);
        chk(fm.ac_state == OFFER_8M, "DMA test starts at 8 MB");
        ac_write_dma(8'h26, 4'h0);          // master tries to shut us up
        chk(fm.ac_state == OFFER_8M,
            "DMA write to 0x26 does NOT walk the ladder");
        chk(!fm.shutup, "DMA write to 0x26 does NOT shut the board up");
        ac_write_dma(8'h24, 4'h2);          // master tries to assign a base
        chk(fm.addr_match == 8'h00, "DMA write to 0x24 assigns no base");
        chk(!fm.configured,          "DMA write to 0x24 does not configure");
        // and the CPU can still configure normally afterwards
        ac_write(8'h24, 4'h2);
        chk(fm.configured && fm.addr_match == 8'hFF,
            "CPU autoconfig still works after the DMA attempts");

        $display("");
        if (errors == 0)
            $display("== fastmem_zii strap: ALL PASS (%0d checks, 0 failures) ==",
                     checks);
        else
            $display("== fastmem_zii strap: %0d FAILURES in %0d checks ==",
                     errors, checks);
        $finish;
    end

    initial begin #500000 $display("TIMEOUT"); $finish; end

endmodule

`default_nettype wire
