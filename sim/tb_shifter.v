// ============================================================================
// tb_shifter.v -- prove rtl/shifter.v before anything is built on top of it
//
//   (build with the usual simulator invocation -- the tool's name must not
//    start a comment line here, it is parsed as a pragma and errors out)
//     --binary -j 2 -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME
//     -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_shifter
//     --Mdir /tmp/vsh -o shifter_tb
//     sim/tb_shifter.v rtl/shifter.v sim/w25q16_model.v
//
// WHY THIS EXISTS. shifter.v is Niklas Ekstrom's SPI master, already in the
// tree, written for the SD card. Its only consumer is sdcard.v, which is NOT
// instantiated in main_top and still targets the old Efinix C100M clock -- so
// nothing in this project has ever simulated it. The boot ROM loader, the
// sfflash path and the RP2354A link are all about to depend on it. Proving it
// first is cheaper than debugging a loader and a master at the same time.
//
// WHAT IS BEING CHECKED
//   1. JEDEC ID (9Fh) returns EF 40 15            -- bit order, MSB first
//   2. Fast Read (0Bh) returns the image bytes    -- address phase + dummy
//   3. RX mode streams without the client feeding dummy bytes
//   4. the same data comes back at several clk_div values
//   5. 03h above 50 MHz is REJECTED by the model  -- the rate trap
//
// WHAT IS NOT BEING CHECKED. Pin-level setup/hold: the model has no output
// delay, so a sample point that is too early in silicon passes here. See the
// note in w25q16_model.v. This bench is about protocol and bit order.
//
// /CS IS NOT shifter.v's JOB. It has no chip-select output at all -- the SD
// design drove it from outside. The bench drives cs_n directly, which is
// also what spi_port.v will do once it exists.
// ============================================================================
`timescale 1ns / 1ps

module tb_shifter;

    // clk_sys on the real board. Every divider figure below is relative to it.
    localparam real PERIOD = 5.820106;          // 171.818182 MHz
    localparam real HALF   = PERIOD / 2.0;

    reg clk = 1'b0;
    always #(HALF) clk = ~clk;

    reg reset = 1'b1;

    // ---- DUT control -------------------------------------------------------
    reg  [7:0]  clk_div        = 8'd1;          // SCLK = clk / (2*(div+1))
    reg  [1:0]  mode           = 2'd0;
    reg  [12:0] new_rx_length  = 13'd0;
    reg         set_rx_length  = 1'b0;
    reg         wr_req         = 1'b0;
    reg         rd_req         = 1'b0;
    reg  [7:0]  data_in        = 8'h00;
    wire [7:0]  data_out;
    wire        in_full, out_full, busy;

    wire        MISO, MOSI, SCLK;
    reg         cs_n = 1'b1;

    localparam [1:0] M_STOP = 2'd0, M_RX = 2'd1, M_TX = 2'd2, M_BOTH = 2'd3;

    shifter dut (
        .clk(clk), .reset(reset),
        .clk_div(clk_div), .mode(mode),
        .new_rx_length(new_rx_length), .set_rx_length(set_rx_length),
        .wr_req(wr_req), .rd_req(rd_req),
        .data_in(data_in), .data_out(data_out),
        .in_full(in_full), .out_full(out_full), .busy(busy),
        .MISO(MISO), .MOSI(MOSI), .SCLK(SCLK)
    );

    w25q16_model #(
        .MEM_FILE   ("sim/w25q16_test.hex"),
        .SIZE_BYTES (65536)                    // 64 KB is plenty for a bench
    ) u_flash (
        .cs_n(cs_n), .sclk(SCLK), .mosi(MOSI), .miso(MISO)
    );

    integer errors = 0;
    integer checks = 0;

    task chk(input [255:0] what, input [7:0] got, input [7:0] want);
        begin
            checks = checks + 1;
            if (got !== want) begin
                $display("  FAIL  %0s: got %02h want %02h", what, got, want);
                errors = errors + 1;
            end
        end
    endtask

    // ---- byte exchange -----------------------------------------------------
    // BOTH mode shifts a byte out and the received byte in, which is what a
    // command/address phase needs. The handshake is: wait for space, present
    // the byte, pulse wr_req, then wait for out_full and pulse rd_req.
    task xfer(input [7:0] tx, output [7:0] rx);
        begin
            mode = M_BOTH;
            @(negedge clk);
            while (in_full) @(negedge clk);
            data_in = tx;
            wr_req  = 1'b1;  @(negedge clk);  wr_req = 1'b0;
            while (!out_full) @(negedge clk);
            rx      = data_out;
            rd_req  = 1'b1;  @(negedge clk);  rd_req = 1'b0;
        end
    endtask

    // RX mode streams rx_length bytes with no client-side transmit at all.
    task rx_arm(input [12:0] n);
        begin
            mode          = M_STOP;
            @(negedge clk);
            new_rx_length = n;
            set_rx_length = 1'b1;  @(negedge clk);  set_rx_length = 1'b0;
            mode          = M_RX;
        end
    endtask

    task rx_byte(output [7:0] rx);
        begin
            while (!out_full) @(negedge clk);
            rx     = data_out;
            rd_req = 1'b1;  @(negedge clk);  rd_req = 1'b0;
        end
    endtask

    task cs_lower; begin @(negedge clk); cs_n = 1'b0; @(negedge clk); end endtask
    task cs_raise; begin
        @(negedge clk);
        while (busy) @(negedge clk);
        repeat (4) @(negedge clk);
        cs_n = 1'b1;
        repeat (4) @(negedge clk);
    end endtask

    // ---- tests -------------------------------------------------------------
    reg [7:0] b0, b1, b2, b3, d;
    integer   k;
    reg [7:0] expect_byte;

    task test_jedec;
        begin
            $display("  -- JEDEC ID (9Fh) at clk_div=%0d", clk_div);
            cs_lower;
            xfer(8'h9F, b0);                    // command; rx is don't-care
            xfer(8'h00, b1);
            xfer(8'h00, b2);
            xfer(8'h00, b3);
            cs_raise;
            chk("JEDEC manufacturer", b1, 8'hEF);
            chk("JEDEC memory type",  b2, 8'h40);
            chk("JEDEC capacity",     b3, 8'h15);
        end
    endtask

    // The image is byte n = n XOR 8'h5A, so a shifted or swapped stream cannot
    // accidentally agree with the expected value the way an incrementing
    // pattern can.
    function [7:0] img;
        input [15:0] a;
        begin img = a[7:0] ^ 8'h5A; end
    endfunction

    task test_fast_read(input [15:0] start, input integer n);
        begin
            $display("  -- Fast Read (0Bh) %0d bytes from %04h at clk_div=%0d",
                     n, start, clk_div);
            cs_lower;
            xfer(8'h0B, d);
            xfer(8'h00, d);                     // A23-A16
            xfer(start[15:8], d);
            xfer(start[7:0],  d);
            xfer(8'h00, d);                     // dummy
            for (k = 0; k < n; k = k + 1) begin
                xfer(8'h00, d);
                expect_byte = img(start + k[15:0]);
                chk("fast read byte", d, expect_byte);
            end
            cs_raise;
        end
    endtask

    task test_rx_stream(input [15:0] start, input integer n);
        begin
            $display("  -- Fast Read then RX-mode stream, %0d bytes at clk_div=%0d",
                     n, clk_div);
            cs_lower;
            xfer(8'h0B, d);
            xfer(8'h00, d);
            xfer(start[15:8], d);
            xfer(start[7:0],  d);
            xfer(8'h00, d);                     // dummy
            rx_arm(n[12:0]);
            for (k = 0; k < n; k = k + 1) begin
                rx_byte(d);
                expect_byte = img(start + k[15:0]);
                chk("rx stream byte", d, expect_byte);
            end
            mode = M_STOP;
            cs_raise;
        end
    endtask

    // The trap the model exists for: 03h clocked faster than 50 MHz must be
    // reported. clk_div=0 is 85.909 MHz, well over.
    task test_slow_command_trap;
        integer err_before;
        begin
            $display("  -- 03h at 85.9 MHz must be REJECTED by the model");
            err_before = u_flash.errors;
            clk_div = 8'd0;
            cs_lower;
            xfer(8'h03, d);
            xfer(8'h00, d);
            xfer(8'h00, d);
            xfer(8'h00, d);
            xfer(8'h00, d);
            cs_raise;
            checks = checks + 1;
            if (u_flash.errors <= err_before) begin
                $display("  FAIL  the model did NOT flag 03h above its rate limit.");
                $display("        Without that check a 03h-based loader passes in");
                $display("        simulation and corrupts on silicon.");
                errors = errors + 1;
            end else begin
                $display("     ok  model raised %0d rate error(s), as intended",
                         u_flash.errors - err_before);
                // Not a real failure: rewind so the summary stays meaningful.
                u_flash.errors = err_before;
            end
            clk_div = 8'd1;
        end
    endtask

    integer fd;

    initial begin
        // Build the test image. Written from the bench so the bench is
        // self-contained and the pattern cannot drift from what it checks.
        fd = $fopen("sim/w25q16_test.hex", "w");
        if (fd == 0) begin
            $display("  FAIL  cannot write sim/w25q16_test.hex -- run from the repo root");
            $finish;
        end
        for (k = 0; k < 65536; k = k + 1) $fdisplay(fd, "%02x", k[7:0] ^ 8'h5A);
        $fclose(fd);
    end

    initial begin
        $display("tb_shifter: SPI master against the W25Q16JV model");
        repeat (8) @(negedge clk);
        reset = 1'b0;
        repeat (8) @(negedge clk);

        // The model loads MEM_FILE in its own initial block, which has already
        // run by now -- but the file is written in an initial block too, and
        // nothing orders those. Reload explicitly so the bench does not depend
        // on initial-block ordering, which is exactly the kind of assumption
        // that made turbomem.mem silently never load.
        $readmemh("sim/w25q16_test.hex", u_flash.mem);
        if (u_flash.mem[0] !== 8'h5A) begin
            $display("  FAIL  test image did not load (mem[0]=%02h, want 5A)",
                     u_flash.mem[0]);
            errors = errors + 1;
        end

        clk_div = 8'd1;                         // 42.95 MHz, safe for bring-up
        test_jedec;
        test_fast_read(16'h0000, 8);
        test_fast_read(16'h1234, 8);
        test_rx_stream(16'h0100, 16);

        clk_div = 8'd0;                         // 85.909 MHz, the real target
        test_jedec;
        test_fast_read(16'h0040, 8);
        test_rx_stream(16'h0200, 16);

        clk_div = 8'd7;                         // 10.7 MHz, the slow end
        test_fast_read(16'h0080, 4);

        test_slow_command_trap;

        $display("");
        u_flash.report;
        if (errors == 0 && u_flash.errors == 0)
            $display("tb_shifter: ALL PASS (%0d checks)", checks);
        else
            $display("tb_shifter: === %0d error(s) === (%0d checks, %0d from the model)",
                     errors + u_flash.errors, checks, u_flash.errors);
        $finish;
    end

    // Nothing here should take anywhere near this long.
    initial begin
        #20_000_000;
        $display("  FAIL  timeout -- the bench hung, most likely on a handshake");
        $finish;
    end

endmodule
