`timescale 1ns/1ps
`default_nettype none
//=============================================================================
// tb_fastmem_maprom.v -- the mapROM window, and the OVL reset overlay
//=============================================================================
//
// WHY THIS EXISTS
//
// THE mapROM WINDOW HAD NEVER BEEN SIMULATED. tb_fastmem_strap and
// tb_fastmem_dma both tie maprom_active to 1'b0, so mr_boot, mr_ext, mr_space
// and the shadow address mapping in sdram_word were carried from base64 and
// integrated without a single check ever running against them. The old
// tb_bootrom_zii exercised the CONTROL REGISTER that set maprom_active; it
// never looked at what the window then did.
//
// HOW IT CHECKS THE MAPPING
//
// sdram_model_checked indexes its array with lin(r,b,c) = {r,b,c}, which is
// exactly the word address sdram_ctrl is handed. So the flat index IS the
// controller's addr, and the bench can preload the shadow directly:
//
//     bank 0, the $F80000 Kickstart bank   mem.mem[24'h400000 + off]
//     bank 1, the $E00000 extended bank    mem.mem[24'h440000 + off]
//
// matching sdram_word = {5'b01000, mr_ext, a[18:1]}. Reading a known pattern
// back through the CPU window proves the whole path -- decode, bank select,
// offset and mirroring -- rather than inspecting saddr bits and hoping.
//
// WHAT OVL IS FOR
//
// At reset the 68000 fetches SP from $000000 and PC from $000004. Without the
// overlay in the window those two longwords come from the SOCKETED ROM via the
// motherboard's own overlay, while everything from $F80000 onward comes from
// the shadow -- so a Kickstart in U9 that differs from the socketed one
// disagrees with its own reset vector. rev 2B's flash.v handles this with
// FLASH_A19 = A[19] || OVL; this is the same thing, and group [4] below is the
// test that it actually happens.
//
// Build: sim/run_fastmem_maprom.sh
//=============================================================================
module tb_fastmem_maprom;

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
        .maprom_load(mr_load), .maprom_active(mr_active),
        .rst_amiga(rst_amiga)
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
    // The window's controls, driven by the tests rather than tied off. Both
    // existing fastmem benches tie maprom_active low, which is why nothing had
    // ever exercised mr_boot, mr_ext, mr_space or the shadow address mapping.
    reg mr_load = 1'b0, mr_active = 1'b0, rst_amiga = 1'b0;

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


    // A bus cycle to an address fastmem does NOT own. On the real machine the
    // CIA acknowledges these; here nothing does, so waiting for DTACK would
    // just time out. That is not a defect being masked -- groups [5] and [6]
    // are asserting that fastmem WATCHES the bus for $BFxxxx, not that it
    // answers there, and fm_sel_addr staying low for it is part of the point.
    task foreign_cycle(input is_write, input [23:1] wa);
        begin
            @(negedge clk);
            a    <= wa;
            rw   <= ~is_write;
            d_in <= 16'h00FF;
            @(negedge clk);
            as_n  <= 1'b0;
            @(negedge clk);
            uds_n <= 1'b0;
            lds_n <= 1'b0;
            // Long enough for the ovl logic to see the condition, which is
            // level-sensitive on clk and needs only one edge.
            repeat (6) @(negedge clk);
            chk(fm_sel_addr === 1'b0, "$BFxxxx is never ours");
            as_n  <= 1'b1;
            uds_n <= 1'b1;
            lds_n <= 1'b1;
            @(negedge clk);
        end
    endtask

    //---------------------------------------------------------------- the tests
    localparam [23:0] BANK0 = 24'h400000;   // shadow, $F80000 Kickstart bank
    localparam [23:0] BANK1 = 24'h440000;   // shadow, $E00000 extended bank

    initial begin
        do_reset;
        wait_n = 0;
        while (sd_ready !== 1'b1 && wait_n < 100000) begin
            @(negedge clk); wait_n = wait_n + 1;
        end
        chk(sd_ready === 1'b1, "SDRAM controller reaches ready");

        // A known pattern at the first word of each bank, and one deeper in
        // bank 0 so an offset error cannot hide behind a correct bank select.
        mem.mem[BANK0]            = 16'hCAFE;
        mem.mem[BANK0 + 24'h0040] = 16'h1234;
        mem.mem[BANK1]            = 16'hBEEF;

        // --- 1. With the window off, nothing here is ours ------------------
        // This is the state both older benches are permanently in, which is
        // why they could not have caught anything below.
        $display("\n[1] maprom_active low: the window is inert");
        mr_active = 1'b0;
        @(negedge clk);
        // rw MUST be high for these. mr_space ANDs rw with maprom_active, so
        // a check taken while rw is low passes from the write protect alone
        // and proves nothing about the decode.
        force rw = 1'b1;
        force a = 23'h7C0000;                       // $F80000
        @(negedge clk);
        chk(fm_sel_addr === 1'b0, "$F80000 not ours while inactive");
        force a = 23'h000000;
        @(negedge clk);
        chk(fm_sel_addr === 1'b0, "$000000 not ours while inactive");
        release a; release rw;

        // --- 2. The $F80000 Kickstart bank ---------------------------------
        $display("\n[2] $F80000 reads bank 0 of the shadow");
        mr_active = 1'b1;
        cpu_read(23'h7C0000);
        chk(got === 16'hCAFE, "$F80000 -> shadow bank 0 word 0");
        cpu_read(23'h7C0040);                       // $F80080, word +$40
        chk(got === 16'h1234, "$F80080 -> shadow bank 0 word $40");

        // --- 3. The $E00000 extended bank ----------------------------------
        // A 1 MB image is two SIMULTANEOUSLY VISIBLE banks, as on a stock
        // A500/A2000 with a Hyperion-style ROM -- not a switcher. Both answer
        // at once, which is what this pair of checks is really asserting.
        $display("\n[3] $E00000 reads bank 1, at the same time");
        cpu_read(23'h700000);                       // $E00000
        chk(got === 16'hBEEF, "$E00000 -> shadow bank 1 word 0");
        cpu_read(23'h7C0000);
        chk(got === 16'hCAFE, "$F80000 still bank 0 afterwards");

        // --- 4. OVL: the reset overlay -------------------------------------
        $display("\n[4] OVL serves $000000 from the Kickstart bank");
        chk(fm.ovl === 1'b1, "OVL set out of reset");
        cpu_read(23'h000000);
        chk(got === 16'hCAFE, "$000000 -> bank 0 word 0 while OVL set");
        cpu_read(23'h000040);
        chk(got === 16'h1234, "$000080 -> bank 0 word $40 while OVL set");

        // a[19] is dropped by sdram_word, so the 1 MB overlay region mirrors
        // the 512 KB bank twice. flash.v gets the same from forcing A19 high.
        cpu_read(23'h040000);                       // $080000
        chk(got === 16'hCAFE, "$080000 mirrors $000000 while OVL set");

        // --- 5. A read of $BFxxxx must NOT clear it ------------------------
        // Kickstart reads CIA registers long before it writes one. Clearing on
        // a read would drop the overlay mid-fetch.
        $display("\n[5] Reading $BFxxxx leaves OVL alone");
        foreign_cycle(1'b0, 23'h5FF000);            // $BFE000, a CIA-A read
        chk(fm.ovl === 1'b1, "OVL survives a $BFxxxx READ");
        cpu_read(23'h000000);
        chk(got === 16'hCAFE, "$000000 still overlaid after the read");

        // --- 6. A write to $BFxxxx clears it -------------------------------
        $display("\n[6] Writing $BFxxxx clears OVL");
        foreign_cycle(1'b1, 23'h5FF000);            // $BFE000, the CIA-A write
        chk(fm.ovl === 1'b0, "OVL cleared by a $BFxxxx WRITE");
        @(negedge clk);
        // Same trap: foreign_cycle left rw low, and mutation testing showed
        // this check passing on a mutant where ovl never cleared at all,
        // because the write protect was zeroing mr_space regardless.
        force rw = 1'b1;
        force a = 23'h000000;
        @(negedge clk);
        chk(fm_sel_addr === 1'b0, "$000000 no longer ours once OVL is clear");
        release a; release rw;

        // and the real ROM windows are untouched by that
        cpu_read(23'h7C0000);
        chk(got === 16'hCAFE, "$F80000 unaffected by OVL clearing");
        cpu_read(23'h700000);
        chk(got === 16'hBEEF, "$E00000 unaffected by OVL clearing");

        // --- 6b. The clear watches CPU /AS, not the address alone ----------
        // Our /AS is the 68SEC000's. During DMA the CPU is off the bus and
        // that pin is pulled up, so a DMA cycle cannot clear the overlay --
        // which is the behaviour rev 2B's flash.v relies on too. Drive the
        // address without /AS and check nothing moves.
        $display("\n[6b] The clear needs /AS, not just the address");
        rst_amiga = 1'b1; repeat (4) @(negedge clk); rst_amiga = 1'b0;
        @(negedge clk);
        chk(fm.ovl === 1'b1, "OVL set before the no-/AS attempt");
        force a  = 23'h5FF000;                      // $BFE000
        force rw = 1'b0;                            // a write...
        repeat (6) @(negedge clk);                  // ...but /AS stays high
        chk(fm.ovl === 1'b1, "OVL survives $BFxxxx with /AS negated");
        release a; release rw;
        @(negedge clk);

        // --- 7. A warm reset brings the overlay back -----------------------
        // THE BUG THIS CATCHES: ovl was first written to set from `reset`,
        // which is main_top's sys_reset -- driven by !pll_locked alone. It
        // would have worked exactly once per power cycle and then stayed clear
        // through every warm reset, with the CPU re-fetching SP and PC from
        // $000000 with no overlay. It follows the Amiga's /RESET line instead.
        $display("\n[7] A warm reset re-asserts OVL");
        rst_amiga = 1'b1;
        repeat (4) @(negedge clk);
        chk(fm.ovl === 1'b1, "OVL set again by the Amiga reset line");
        rst_amiga = 1'b0;
        repeat (2) @(negedge clk);
        chk(fm.ovl === 1'b1, "and stays set after the line releases");
        cpu_read(23'h000000);
        chk(got === 16'hCAFE, "$000000 overlaid again after a warm reset");

        //------------------------------------------------------------- verdict
        $display("");
        if (errors == 0)
            $display("== fastmem_zii mapROM + OVL: ALL PASS (%0d checks, 0 failures) ==",
                     checks);
        else
            $display("== fastmem_zii mapROM + OVL: %0d FAILURES in %0d checks ==",
                     errors, checks);
        $finish;
    end

endmodule

`default_nettype wire
