`timescale 1ns/1ps
`default_nettype none
//
// tb_main_top.v -- milestone 2 integration test.
//
// Lint proves main_top elaborates. This proves it WORKS: that sdram_bist and
// sdram_ctrl agree on the req/ack handshake and the self test actually passes
// against the timing-enforcing model. A handshake deadlock is the likeliest
// integration bug and it looks identical to a working build until the LED
// never goes solid.
//
// pll85 here is a free-running sim stub, so the 7 MHz grid never locks. That is
// fine: grid_locked gates only the LED, not the SDRAM path, whose reset comes
// from pll_locked alone.
//
module tb_main_top;

    reg C7M_3V3 = 0;
    always #70.4845 C7M_3V3 = ~C7M_3V3;      // 7.09379 MHz PAL

    wire CLKCPU, OE_ABUS, OE_D_HIGH, OE_D_LOW, DATA_DIR;
    wire CP_BUF_OE, CP_D_DIR, CP_RESET, SD_CS;
    wire A0_SDRAM, A1_SDRAM, A2_SDRAM, A3_SDRAM, A4_SDRAM, A5_SDRAM, A6_SDRAM, A7_SDRAM, A8_SDRAM, A9_SDRAM, A10_SDRAM, A11_SDRAM, A12_SDRAM;
    wire BA0_SDRAM, BA1_SDRAM, CS_SDRAM, RAS_SDRAM, CAS_SDRAM, WE_SDRAM, CKE_SDRAM, CLK_SDRAM, LDQM_SDRAM, UDQM_SDRAM;
    wire DQ0, DQ1, DQ2, DQ3, DQ4, DQ5, DQ6, DQ7, DQ8, DQ9, DQ10, DQ11, DQ12, DQ13, DQ14, DQ15;

    main_top uut (
        .C7M_3V3(C7M_3V3), .CLKCPU(CLKCPU),
        .OE_ABUS(OE_ABUS), .OE_D_HIGH(OE_D_HIGH), .OE_D_LOW(OE_D_LOW),
        .DATA_DIR(DATA_DIR), .CP_BUF_OE(CP_BUF_OE), .CP_D_DIR(CP_D_DIR),
        .CP_RESET(CP_RESET), .SD_CS(SD_CS),
        .A0_SDRAM(A0_SDRAM),
        .A1_SDRAM(A1_SDRAM),
        .A2_SDRAM(A2_SDRAM),
        .A3_SDRAM(A3_SDRAM),
        .A4_SDRAM(A4_SDRAM),
        .A5_SDRAM(A5_SDRAM),
        .A6_SDRAM(A6_SDRAM),
        .A7_SDRAM(A7_SDRAM),
        .A8_SDRAM(A8_SDRAM),
        .A9_SDRAM(A9_SDRAM),
        .A10_SDRAM(A10_SDRAM),
        .A11_SDRAM(A11_SDRAM),
        .A12_SDRAM(A12_SDRAM),
        .BA0_SDRAM(BA0_SDRAM),
        .BA1_SDRAM(BA1_SDRAM),
        .CS_SDRAM(CS_SDRAM),
        .RAS_SDRAM(RAS_SDRAM),
        .CAS_SDRAM(CAS_SDRAM),
        .WE_SDRAM(WE_SDRAM),
        .CKE_SDRAM(CKE_SDRAM),
        .CLK_SDRAM(CLK_SDRAM),
        .LDQM_SDRAM(LDQM_SDRAM),
        .UDQM_SDRAM(UDQM_SDRAM),
        .DQ0(DQ0),
        .DQ1(DQ1),
        .DQ2(DQ2),
        .DQ3(DQ3),
        .DQ4(DQ4),
        .DQ5(DQ5),
        .DQ6(DQ6),
        .DQ7(DQ7),
        .DQ8(DQ8),
        .DQ9(DQ9),
        .DQ10(DQ10),
        .DQ11(DQ11),
        .DQ12(DQ12),
        .DQ13(DQ13),
        .DQ14(DQ14),
        .DQ15(DQ15)
    );

    // The SDRAM. Note CLK_SDRAM, not clk_sys: this is the clock the part
    // actually receives, so the model sees the same inverted phase the real
    // chip will.
    sdram_model_checked #(
        .CAS_LAT  (2),
        .T_RCD_NS (18.0),
        .T_RP_NS  (18.0),
        .T_RFC_NS (60.0)
    ) sdram (
        .clk  (CLK_SDRAM),
        .cke  (CKE_SDRAM),
        .cs_n (CS_SDRAM),
        .ras_n(RAS_SDRAM),
        .cas_n(CAS_SDRAM),
        .we_n (WE_SDRAM),
        .a    ({A12_SDRAM, A11_SDRAM, A10_SDRAM, A9_SDRAM, A8_SDRAM, A7_SDRAM,
                A6_SDRAM, A5_SDRAM, A4_SDRAM, A3_SDRAM, A2_SDRAM, A1_SDRAM,
                A0_SDRAM}),
        .ba   ({BA1_SDRAM, BA0_SDRAM}),
        .dq   ({DQ15, DQ14, DQ13, DQ12, DQ11, DQ10, DQ9, DQ8,
                DQ7,  DQ6,  DQ5,  DQ4,  DQ3,  DQ2,  DQ1, DQ0}),
        .dqm  ({UDQM_SDRAM, LDQM_SDRAM})
    );

    // ---- checks ----------------------------------------------------------
    integer errors = 0;

    task chk(input cond, input [1023:0] what);
        begin
            if (cond) $display("  PASS  %0s", what);
            else begin $display("  FAIL  %0s", what); errors = errors + 1; end
        end
    endtask

    initial begin
        $display("");
        $display("=== SF2000 milestone 2 integration ===========================");

        // The card must be inert the entire time, not just at the end.
        wait (uut.pll_locked);
        chk(OE_ABUS === 1'b1 && OE_D_HIGH === 1'b1 && OE_D_LOW === 1'b1 &&
            DATA_DIR === 1'b1, "Amiga buffers held off at lock");
        chk(CP_BUF_OE === 1'b1 && CP_D_DIR === 1'b0 && CP_RESET === 1'b0,
            "clockport held off at lock");

        wait (uut.sd_ready);
        $display("  SDRAM init complete at %0.1f us", $realtime/1000.0);
        chk(1'b1, "controller reached ready through main_top");

        wait (uut.u_bist.done || uut.u_bist.failed);
        $display("  self test finished at %0.1f us", $realtime/1000.0);
        chk(uut.u_bist.done   === 1'b1, "self test reported done");
        chk(uut.u_bist.failed === 1'b0, "self test reported NO failure");
        if (uut.u_bist.failed)
            $display("    first mismatch @%06h got %04h want %04h",
                     uut.u_bist.fail_addr, uut.u_bist.fail_got,
                     uut.u_bist.fail_want);

        // Still inert after a full sweep.
        chk(OE_ABUS === 1'b1 && OE_D_HIGH === 1'b1 && OE_D_LOW === 1'b1 &&
            DATA_DIR === 1'b1, "Amiga buffers still off after the sweep");

        $display("");
        sdram.report;
        if (errors == 0) $display("== MILESTONE 2 INTEGRATION: ALL PASS ==");
        else             $display("== MILESTONE 2 INTEGRATION: %0d FAILURES ==", errors);
        $display("");
        $finish;
    end

    initial begin
        #50_000_000;
        $display("  *** TIMEOUT -- self test never finished (handshake deadlock?)");
        $finish;
    end

endmodule

`default_nettype wire
