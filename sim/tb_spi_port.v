// ============================================================================
// tb_spi_port.v -- prove rtl/spi_port.v against the W25Q16JV model
//
// Build: see sim/run_spi_port.sh. (The tool's name must not start a comment
// line in this file -- it is parsed as a pragma and errors the build out.)
//
// WHAT IS CHECKED
//   1. JEDEC ID (9Fh) returns EF 40 15 at every divider      -- bit order
//   2. Fast Read (0Bh) returns the image, address + dummy    -- framing
//   3. /CS is held across a whole transaction                -- the model
//      fails if a command arrives without /CS having risen
//   4. PROG_DET tristates the bus and REFUSES transfers
//   5. PROG_DET leaves SS_RP2354 driven HIGH, not floating   -- the asymmetry
//   6. 03h above 50 MHz is rejected by the model             -- the rate trap
//
// WHAT IS NOT CHECKED: pin-level setup and hold. The model has no output
// delay, so a sample point that is too early in silicon passes here. See the
// note in w25q16_model.v -- a pass is about protocol, not timing margin.
// ============================================================================
`timescale 1ns / 1ps

module tb_spi_port;

    localparam real PERIOD = 5.820106;          // clk_sys, 171.818182 MHz
    localparam real HALF   = PERIOD / 2.0;

    reg clk = 1'b0;
    always #(HALF) clk = ~clk;

    reg        reset     = 1'b1;
    reg  [7:0] clk_div   = 8'd1;
    reg        sel_flash = 1'b0;
    reg        sel_rp    = 1'b0;
    reg  [7:0] tx_byte   = 8'h00;
    reg        tx_start  = 1'b0;
    reg        prog_det  = 1'b0;

    wire [7:0] rx_byte;
    wire       rx_valid, busy;
    wire       sclk, mosi, ss_flash_n, ss_rp_n, bus_oe;
    wire       miso;

    spi_port dut (
        .clk(clk), .reset(reset),
        .clk_div(clk_div),
        .sel_flash(sel_flash), .sel_rp(sel_rp),
        .tx_byte(tx_byte), .tx_start(tx_start),
        .rx_byte(rx_byte), .rx_valid(rx_valid), .busy(busy),
        .sclk(sclk), .mosi(mosi), .miso(miso),
        .ss_flash_n(ss_flash_n), .ss_rp_n(ss_rp_n),
        .prog_det(prog_det), .bus_oe(bus_oe)
    );

    // The pins the flash actually sees. main_top will do this tristating for
    // real; modelling it here is what makes check 4 mean anything.
    wire sclk_pin = bus_oe ? sclk       : 1'b0;
    wire mosi_pin = bus_oe ? mosi       : 1'b0;
    wire cs_pin   = bus_oe ? ss_flash_n : 1'b1;   // pulled high when released

    w25q16_model #(
        .MEM_FILE   (""),                  // loaded by $readmemh below
        .SIZE_BYTES (65536)
    ) u_flash (
        .cs_n(cs_pin), .sclk(sclk_pin), .mosi(mosi_pin), .miso(miso)
    );

    integer errors = 0;
    integer checks = 0;

    // Independent watcher: any rx_valid while the bus is released is a
    // completed transfer that should never have started.
    reg watch_rx = 1'b0;
    reg saw_rx   = 1'b0;
    always @(posedge clk) if (watch_rx && rx_valid) saw_rx <= 1'b1;

    task chk8(input [255:0] what, input [7:0] got, input [7:0] want);
        begin
            checks = checks + 1;
            if (got !== want) begin
                $display("  FAIL  %0s: got %02h want %02h", what, got, want);
                errors = errors + 1;
            end
        end
    endtask

    task chk1(input [255:0] what, input got, input want);
        begin
            checks = checks + 1;
            if (got !== want) begin
                $display("  FAIL  %0s: got %b want %b", what, got, want);
                errors = errors + 1;
            end
        end
    endtask

    task xfer(input [7:0] tx, output [7:0] rx);
        begin
            @(negedge clk);
            tx_byte  = tx;
            tx_start = 1'b1;  @(negedge clk);  tx_start = 1'b0;
            while (!rx_valid) @(negedge clk);
            rx = rx_byte;
            @(negedge clk);
        end
    endtask

    task cs_lower; begin @(negedge clk); sel_flash = 1'b1; @(negedge clk); end endtask
    task cs_raise; begin
        @(negedge clk);
        while (busy) @(negedge clk);
        repeat (2) @(negedge clk);
        sel_flash = 1'b0;
        repeat (4) @(negedge clk);
    end endtask

    function [7:0] img;
        input [15:0] a;
        begin img = a[7:0] ^ 8'h5A; end
    endfunction

    reg [7:0] b0, b1, b2, b3, d;
    integer   k, fd, err_before;

    task test_jedec;
        begin
            $display("  -- JEDEC ID at clk_div=%0d", clk_div);
            cs_lower;
            xfer(8'h9F, b0);
            xfer(8'h00, b1);
            xfer(8'h00, b2);
            xfer(8'h00, b3);
            cs_raise;
            chk8("JEDEC manufacturer", b1, 8'hEF);
            chk8("JEDEC memory type",  b2, 8'h40);
            chk8("JEDEC capacity",     b3, 8'h15);
        end
    endtask

    task test_fast_read(input [15:0] start, input integer n);
        begin
            $display("  -- Fast Read %0d bytes from %04h at clk_div=%0d", n, start, clk_div);
            cs_lower;
            xfer(8'h0B, d);
            xfer(8'h00, d);
            xfer(start[15:8], d);
            xfer(start[7:0],  d);
            xfer(8'h00, d);                       // dummy
            for (k = 0; k < n; k = k + 1) begin
                xfer(8'h00, d);
                chk8("fast read byte", d, img(start + k[15:0]));
            end
            cs_raise;
        end
    endtask

    // The whole point of PROG_DET. With a programmer attached the FPGA must
    // release SCLK/MOSI/SS_W25Q16 -- and must NOT release SS_RP2354, which has
    // no pull-up and would float low, handing the programmer's traffic to the
    // RP2354A as well.
    task test_prog_det;
        begin
            $display("  -- PROG_DET releases the bus but holds SS_RP2354 high");
            @(negedge clk); prog_det = 1'b1;
            repeat (6) @(negedge clk);
            chk1("bus_oe released",        bus_oe,   1'b0);
            chk1("SS_RP2354 driven high",  ss_rp_n,  1'b1);

            // A transfer requested now must be refused outright, not accepted
            // and answered with garbage.
            //
            // SAMPLE busy EARLY. The first version of this waited 40 clocks
            // and then checked busy -- but at clk_div=1 a byte takes 32, so an
            // ACCEPTED transfer had already finished and busy read 0 either
            // way. The mutant that removes the !prog_active guard survived it.
            // Four clocks in, an accepted transfer is one bit deep and busy is
            // unambiguously high.
            saw_rx    = 1'b0;
            watch_rx  = 1'b1;
            sel_flash = 1'b1;
            @(negedge clk);
            tx_byte  = 8'h9F;
            tx_start = 1'b1;  @(negedge clk);  tx_start = 1'b0;
            repeat (4) @(negedge clk);
            chk1("transfer refused while released", busy, 1'b0);
            repeat (40) @(negedge clk);
            chk1("no rx_valid while released", saw_rx, 1'b0);
            watch_rx  = 1'b0;
            sel_flash = 1'b0;

            // And selecting the RP2354A must not pull its select low either.
            sel_rp = 1'b1;  repeat (4) @(negedge clk);
            chk1("SS_RP2354 stays high when selected", ss_rp_n, 1'b1);
            sel_rp = 1'b0;

            @(negedge clk); prog_det = 1'b0;
            repeat (6) @(negedge clk);
            chk1("bus_oe restored", bus_oe, 1'b1);
        end
    endtask

    task test_slow_command_trap;
        begin
            $display("  -- 03h at 85.9 MHz must be REJECTED by the model");
            err_before = u_flash.errors;
            clk_div    = 8'd0;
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
                errors = errors + 1;
            end else begin
                $display("     ok  model raised %0d rate error(s), as intended",
                         u_flash.errors - err_before);
                u_flash.errors = err_before;     // not a real failure
            end
            clk_div = 8'd1;
        end
    endtask

    initial begin
        fd = $fopen("sim/w25q16_test.hex", "w");
        if (fd == 0) begin
            $display("  FAIL  cannot write sim/w25q16_test.hex -- run from the repo root");
            $finish;
        end
        for (k = 0; k < 65536; k = k + 1) $fdisplay(fd, "%02x", k[7:0] ^ 8'h5A);
        $fclose(fd);
    end

    initial begin
        $display("tb_spi_port: the U9 / RP2354A SPI master");
        repeat (8) @(negedge clk);
        reset = 1'b0;
        repeat (8) @(negedge clk);

        // Load explicitly rather than trusting initial-block ordering against
        // the $fopen above. Assuming that order is how turbomem.mem came to
        // silently never load.
        $readmemh("sim/w25q16_test.hex", u_flash.mem);
        if (u_flash.mem[0] !== 8'h5A) begin
            $display("  FAIL  test image did not load (mem[0]=%02h, want 5A)", u_flash.mem[0]);
            errors = errors + 1;
        end

        clk_div = 8'd1;
        test_jedec;
        test_fast_read(16'h0000, 8);
        test_fast_read(16'h1234, 8);

        clk_div = 8'd0;                 // 85.909 MHz, the real target
        test_jedec;
        test_fast_read(16'h0040, 16);

        clk_div = 8'd7;
        test_fast_read(16'h0080, 4);

        clk_div = 8'd1;
        test_prog_det;
        test_fast_read(16'h00C0, 4);    // still works afterwards
        test_slow_command_trap;

        $display("");
        u_flash.report;
        if (errors == 0 && u_flash.errors == 0)
            $display("tb_spi_port: ALL PASS (%0d checks)", checks);
        else
            $display("tb_spi_port: === %0d error(s) === (%0d checks, %0d from the model)",
                     errors + u_flash.errors, checks, u_flash.errors);
        $finish;
    end

    initial begin
        #20_000_000;
        $display("  FAIL  timeout -- the bench hung, most likely waiting on rx_valid");
        $finish;
    end

endmodule
