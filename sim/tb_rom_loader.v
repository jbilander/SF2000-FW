// ============================================================================
// tb_rom_loader.v -- rom_loader + spi_port + the flash model + a shadow RAM
//
// Build: see sim/run_rom_loader.sh. (The tool's name must not start a comment
// line in this file -- it is parsed as a pragma and errors the build out.)
//
// BANK_BYTES IS SHRUNK TO 256. A real 512 KB bank is 8.4 million clocks of
// single-bit SPI, roughly half a minute of simulation each, and a 1 MB image
// with its read-back is several minutes. At 256 bytes every state, both banks,
// the checksum stride and all four failure paths run in milliseconds. What the
// small size does NOT test is the 20-bit counters at their real extent -- that
// is arithmetic, stated in the module header, not something measured here.
//
// THIS BENCH CANNOT SEE CLOCK-DOMAIN PROBLEMS, and one got through it. The
// first version of rom_loader fed sd_rdata straight into the 32-bit
// rotate-add. In hardware sd_rdata is captured on clk_cap at 240 degrees
// while run_sum is clocked by clk_sys at 0, so the setup relationship is
// 1.94 ns, not 5.820 -- the design missed by 3.754 ns with TNS -116 and every
// violated path was rdata[*] -> run_sum[*]. The shadow below is a single
// clk_sys array, so there is no second domain here to violate and all 27
// checks passed both before and after the fix. Functional simulation proves
// protocol; only the fitter proves the crossing.
//
// THE SDRAM IS A PLAIN ARRAY HERE, not sdram_ctrl. The controller is already
// verified across 16 configurations by tb_sdram_sf2000; re-running it inside
// this bench would add minutes and test nothing new. What this bench needs
// from the far side is a req/ack client interface that answers correctly, so
// that is what it models -- including a deliberately variable ack delay,
// because a loader that only works when ack comes back in one clock is a
// loader that works only in this bench.
//
// CHECKED
//   1. valid one-bank image  -> ld_ok, correct bytes in the shadow
//   2. byte order            -> first flash byte is the HIGH half of the word
//   3. valid two-bank image  -> both banks copied, to the right addresses
//   4. one-bank image        -> bank 1 of the shadow is NOT written
//   5. blank flash (FF)      -> FAIL_MAGIC, mapROM stays off
//   6. bad checksum          -> FAIL_STREAM
//   7. corrupted shadow      -> FAIL_SHADOW, which is the read-back's whole job
//   8. programmer attached   -> FAIL_PROG and no SPI traffic at all
// ============================================================================
`timescale 1ns / 1ps

module tb_rom_loader;

    localparam real PERIOD = 5.820106;
    localparam real HALF   = PERIOD / 2.0;

    localparam integer BANKB      = 256;              // bytes per bank, shrunk
    localparam [23:0]  SHADOW     = 24'h400000;
    localparam [31:0]  MAGIC      = 32'h5346324B;
    localparam integer FLASH_SIZE = 4096;
    localparam [31:0]  IMG_BASE   = 32'h00000100;     // bank 0 at flash 0x100

    reg clk = 1'b0;
    always #(HALF) clk = ~clk;

    reg reset    = 1'b1;
    reg enable   = 1'b0;
    reg prog_det = 1'b0;

    // ---- DUT <-> SPI port --------------------------------------------------
    wire       sel_flash, tx_start;
    wire [7:0] tx_byte, spi_clk_div;
    wire [7:0] rx_byte;
    wire       rx_valid, spi_busy;
    wire       sclk, mosi, ss_flash_n, ss_rp_n, bus_oe, miso;

    // ---- DUT <-> SDRAM -----------------------------------------------------
    wire        sd_req, sd_we, sd_wr_valid;
    wire [23:0] sd_addr;
    wire [15:0] sd_wdata;
    wire [1:0]  sd_byte_en;
    reg         sd_ack   = 1'b0;
    reg  [15:0] sd_rdata = 16'h0000;

    wire       ld_busy, ld_done, ld_ok;
    wire [2:0] ld_fail_code;

    localparam [2:0] FAIL_NONE  = 3'd0, FAIL_MAGIC  = 3'd1, FAIL_LENGTH = 3'd2,
                     FAIL_STREAM= 3'd3, FAIL_SHADOW = 3'd4, FAIL_PROG   = 3'd5;

    // Mirrors main_top's crossing register. The loader no longer captures
    // sd_rdata itself, so the bench has to provide the same pipeline stage --
    // otherwise it would be verifying a module the design does not instantiate.
    reg [15:0] sd_rdata_q = 16'h0000;
    always @(posedge clk) sd_rdata_q <= sd_rdata;

    rom_loader #(
        .SHADOW_BASE (SHADOW),
        .MAGIC       (MAGIC),
        .SPI_DIV     (8'd0),
        .BANK_BYTES  (BANKB[31:0])
    ) dut (
        .clk(clk), .reset(reset),
        .enable(enable), .sdram_ready(1'b1), .prog_det(prog_det),
        .spi_sel_flash(sel_flash), .spi_tx_byte(tx_byte),
        .spi_tx_start(tx_start), .spi_rx_byte(rx_byte),
        .spi_rx_valid(rx_valid), .spi_busy(spi_busy), .spi_clk_div(spi_clk_div),
        .sd_req(sd_req), .sd_we(sd_we), .sd_wr_valid(sd_wr_valid),
        .sd_addr(sd_addr), .sd_wdata(sd_wdata), .sd_byte_en(sd_byte_en),
        .sd_ack(sd_ack), .sd_rdata_q(sd_rdata_q),
        .ld_busy(ld_busy), .ld_done(ld_done), .ld_ok(ld_ok),
        .ld_fail_code(ld_fail_code)
    );

    spi_port u_spi (
        .clk(clk), .reset(reset), .clk_div(spi_clk_div),
        .sel_flash(sel_flash), .sel_rp(1'b0),
        .tx_byte(tx_byte), .tx_start(tx_start),
        .rx_byte(rx_byte), .rx_valid(rx_valid), .busy(spi_busy),
        .sclk(sclk), .mosi(mosi), .miso(miso),
        .ss_flash_n(ss_flash_n), .ss_rp_n(ss_rp_n),
        .prog_det(prog_det), .bus_oe(bus_oe)
    );

    wire sclk_pin = bus_oe ? sclk       : 1'b0;
    wire mosi_pin = bus_oe ? mosi       : 1'b0;
    wire cs_pin   = bus_oe ? ss_flash_n : 1'b1;

    w25q16_model #(.MEM_FILE(""), .SIZE_BYTES(FLASH_SIZE)) u_flash (
        .cs_n(cs_pin), .sclk(sclk_pin), .mosi(mosi_pin), .miso(miso)
    );

    // ---- shadow RAM, with a variable ack delay -----------------------------
    reg [15:0] shadow [0:1023];
    reg [15:0] shadow_seen [0:1023];      // 1 = this word was written
    integer    si;
    // sd_rdata MUST NOT SURVIVE THE ACK CYCLE. sdram_ctrl captures rdata with
    // an unconditional clk_cap pad register, so it is overwritten on every
    // edge; sdram_ctrl.v:278 states the rule -- "rdata must be read in the
    // cycle ack is high, because it no longer holds afterwards."
    //
    // The first version of this model latched the word on ack and held it
    // until the next read, which is far more generous than the hardware. A
    // mutant that bypassed the parent's crossing register entirely -- reading
    // sd_rdata combinationally, which cannot work on silicon -- passed all 30
    // checks against that model. Driving garbage outside the ack cycle is what
    // makes the bench enforce the contract the controller actually offers.
    reg [15:0] rot = 16'hBEEF;
    always @(posedge clk) rot <= {rot[14:0], rot[15] ^ rot[13]};

    reg [2:0]  ack_dly = 3'd0;
    reg [2:0]  ack_cnt = 3'd0;
    integer    writes  = 0;

    always @(posedge clk) begin
        if (reset) begin
            sd_ack  <= 1'b0;
            ack_cnt <= 3'd0;
        end else if (sd_req && !sd_ack) begin
            if (ack_cnt == ack_dly) begin
                ack_cnt <= 3'd0;
                sd_ack  <= 1'b1;
                if (sd_we) begin
                    shadow[sd_addr - SHADOW]      <= sd_wdata;
                    shadow_seen[sd_addr - SHADOW] <= 16'd1;
                    writes <= writes + 1;
                end else begin
                    sd_rdata <= shadow[sd_addr - SHADOW];   // valid THIS cycle only
                end
                // Vary the delay run to run so the loader cannot depend on a
                // fixed latency. A loader that only works at ack_dly=0 is one
                // that only works in this bench.
                ack_dly <= ack_dly + 3'd1;
            end else begin
                ack_cnt <= ack_cnt + 3'd1;
            end
        end else if (!sd_req) begin
            sd_ack <= 1'b0;
        end
        // Outside the single ack cycle the bus carries nothing the reader may
        // trust. Anything that depends on sd_rdata persisting now reads noise.
        if (!(sd_req && !sd_ack && ack_cnt == ack_dly && !sd_we))
            sd_rdata <= rot;
    end

    // ---- SPI activity watchdog, for the PROG_DET case ----------------------
    reg saw_sclk = 1'b0;
    always @(posedge sclk_pin) saw_sclk <= 1'b1;

    integer errors = 0;
    integer checks = 0;

    task chk(input [255:0] what, input [31:0] got, input [31:0] want);
        begin
            checks = checks + 1;
            if (got !== want) begin
                $display("  FAIL  %0s: got %08h want %08h", what, got, want);
                errors = errors + 1;
            end
        end
    endtask

    // ---- image construction ------------------------------------------------
    // Content is byte n = (n*7 + 0x31) & FF -- not an increment, so a stream
    // that is shifted or swapped cannot coincidentally match.
    function [7:0] img_byte;
        input integer n;
        begin img_byte = (n * 7 + 8'h31) & 8'hFF; end
    endfunction

    reg [31:0] calc_sum;
    reg [31:0] w32;
    integer    bi, nbytes;

    task build_image(input integer banks, input integer corrupt_sum);
        begin
            for (si = 0; si < FLASH_SIZE; si = si + 1) u_flash.mem[si] = 8'hFF;
            nbytes = banks * BANKB;

            // rotate-add over 32-bit big-endian longwords: base64's sum_bank
            calc_sum = 32'd0;
            for (bi = 0; bi < nbytes; bi = bi + 4) begin
                w32 = {img_byte(bi), img_byte(bi+1), img_byte(bi+2), img_byte(bi+3)};
                calc_sum = {calc_sum[30:0], calc_sum[31]} + w32;
            end
            if (corrupt_sum) calc_sum = calc_sum ^ 32'h0000_0001;

            u_flash.mem[0] = MAGIC[31:24];  u_flash.mem[1] = MAGIC[23:16];
            u_flash.mem[2] = MAGIC[15:8];   u_flash.mem[3] = MAGIC[7:0];
            u_flash.mem[4] = 8'h00;         u_flash.mem[5] = 8'h00;
            u_flash.mem[6] = ((banks*BANKB) >> 8) & 8'hFF;
            u_flash.mem[7] =  (banks*BANKB)       & 8'hFF;
            u_flash.mem[8] = IMG_BASE[31:24]; u_flash.mem[9]  = IMG_BASE[23:16];
            u_flash.mem[10]= IMG_BASE[15:8];  u_flash.mem[11] = IMG_BASE[7:0];
            u_flash.mem[12]= calc_sum[31:24]; u_flash.mem[13] = calc_sum[23:16];
            u_flash.mem[14]= calc_sum[15:8];  u_flash.mem[15] = calc_sum[7:0];

            for (bi = 0; bi < nbytes; bi = bi + 1)
                u_flash.mem[IMG_BASE + bi] = img_byte(bi);
        end
    endtask

    task clear_shadow;
        begin
            for (si = 0; si < 1024; si = si + 1) begin
                shadow[si]      = 16'hDEAD;
                shadow_seen[si] = 16'd0;
            end
            writes = 0;
        end
    endtask

    // The DUT is reset between cases ON PURPOSE. ld_done latches, because on
    // real hardware the image is loaded exactly once per power cycle and a
    // second attempt would mean something had gone badly wrong. The first
    // version of this task omitted the reset, so every case after the first
    // saw ld_done already high, returned instantly and re-reported the
    // PREVIOUS result -- which read as the loader passing every failure test.
    task run_loader;
        begin
            @(negedge clk); reset = 1'b1; enable = 1'b0;
            repeat (4) @(negedge clk);
            reset = 1'b0;
            repeat (4) @(negedge clk);
            saw_sclk = 1'b0;
            @(negedge clk); enable = 1'b1;
            while (!ld_done) @(negedge clk);
            @(negedge clk); enable = 1'b0;
            repeat (4) @(negedge clk);
        end
    endtask

    integer w;

    initial begin
        $display("tb_rom_loader: flash -> SDRAM shadow, %0d bytes per bank", BANKB);
        clear_shadow;
        repeat (8) @(negedge clk);
        reset = 1'b0;
        repeat (8) @(negedge clk);

        // ---- 1/2: one bank, valid --------------------------------------
        $display("  -- one bank, valid image");
        build_image(1, 0);
        clear_shadow;
        run_loader;
        chk("ld_ok",        {31'd0, ld_ok},   32'd1);
        chk("fail code",    {29'd0, ld_fail_code}, {29'd0, FAIL_NONE});
        chk("words written", writes[31:0],    (BANKB/2));
        // Byte order: flash byte 0 is the HIGH half of shadow word 0.
        chk("shadow[0] byte order", {16'd0, shadow[0]},
            {16'd0, img_byte(0), img_byte(1)});
        chk("shadow[1]",            {16'd0, shadow[1]},
            {16'd0, img_byte(2), img_byte(3)});
        chk("shadow last",          {16'd0, shadow[(BANKB/2)-1]},
            {16'd0, img_byte(BANKB-2), img_byte(BANKB-1)});

        // ---- 4: bank 1 untouched by a one-bank image --------------------
        chk("bank 1 not written", {31'd0, shadow_seen[BANKB/2][0]}, 32'd0);

        // ---- 3: two banks ------------------------------------------------
        $display("  -- two banks, valid image");
        build_image(2, 0);
        clear_shadow;
        run_loader;
        chk("ld_ok (2 banks)",     {31'd0, ld_ok}, 32'd1);
        chk("words written",       writes[31:0],   (BANKB));
        chk("bank1 first word",    {16'd0, shadow[BANKB/2]},
            {16'd0, img_byte(BANKB), img_byte(BANKB+1)});
        chk("bank1 last word",     {16'd0, shadow[BANKB-1]},
            {16'd0, img_byte(2*BANKB-2), img_byte(2*BANKB-1)});

        // ---- 5: blank flash ----------------------------------------------
        $display("  -- blank flash must fall back, not hang");
        for (si = 0; si < FLASH_SIZE; si = si + 1) u_flash.mem[si] = 8'hFF;
        clear_shadow;
        run_loader;
        chk("ld_ok on blank",   {31'd0, ld_ok},        32'd0);
        chk("FAIL_MAGIC",       {29'd0, ld_fail_code}, {29'd0, FAIL_MAGIC});
        chk("no writes",        writes[31:0],          32'd0);

        // ---- 5b: bad length ------------------------------------------------
        // This case did not exist until a mutant exposed the gap: forcing
        // len_ok to 1 passed all 27 checks, because nothing ever presented a
        // header whose length was neither one bank nor two. A bogus length
        // that is a MULTIPLE of the real one would still checksum correctly
        // on the bytes actually copied, so only the length test can catch it.
        $display("  -- header length that is neither one bank nor two");
        build_image(1, 0);
        u_flash.mem[6] = 8'h01;             // 0x0180 = 384: not BANKB (256),
        u_flash.mem[7] = 8'h80;             //   not 2*BANKB (512)
        clear_shadow;
        run_loader;
        chk("ld_ok on bad length",  {31'd0, ld_ok},        32'd0);
        chk("FAIL_LENGTH",          {29'd0, ld_fail_code}, {29'd0, FAIL_LENGTH});
        chk("no writes on bad len", writes[31:0],          32'd0);

        // ---- 6: bad checksum ----------------------------------------------
        $display("  -- wrong checksum in the header");
        build_image(1, 1);
        clear_shadow;
        run_loader;
        chk("ld_ok on bad sum", {31'd0, ld_ok},        32'd0);
        chk("FAIL_STREAM",      {29'd0, ld_fail_code}, {29'd0, FAIL_STREAM});

        // ---- 7: shadow corrupted after the copy ---------------------------
        // The read-back exists for exactly this: the SPI stream is clean, so
        // the stream checksum passes, and only re-reading through the SDRAM
        // catches it. Forcing one word wrong is the cheapest stand-in for an
        // address-mapping bug.
        $display("  -- shadow corrupted: only the read-back can catch it");
        build_image(1, 0);
        clear_shadow;
        force_corrupt = 1'b1;
        run_loader;
        force_corrupt = 1'b0;
        chk("ld_ok on bad shadow", {31'd0, ld_ok},        32'd0);
        chk("FAIL_SHADOW",         {29'd0, ld_fail_code}, {29'd0, FAIL_SHADOW});

        // ---- 8: programmer attached ---------------------------------------
        $display("  -- programmer on J15: no SPI traffic, no mapROM");
        build_image(1, 0);
        clear_shadow;
        prog_det = 1'b1;
        repeat (6) @(negedge clk);
        run_loader;
        chk("ld_ok with programmer", {31'd0, ld_ok},        32'd0);
        chk("FAIL_PROG",             {29'd0, ld_fail_code}, {29'd0, FAIL_PROG});
        chk("no SCLK at all",        {31'd0, saw_sclk},     32'd0);
        chk("no writes",             writes[31:0],          32'd0);
        prog_det = 1'b0;

        // ---- 9: programmer appears MID-COPY -------------------------------
        // The abort path, added after mutation testing showed that losing the
        // bus part way through deadlocks rather than fails.
        $display("  -- programmer plugged in mid-copy: abort, do not hang");
        build_image(2, 0);
        clear_shadow;
        @(negedge clk); reset = 1'b1; repeat (4) @(negedge clk);
        reset = 1'b0; repeat (4) @(negedge clk);
        @(negedge clk); enable = 1'b1;
        while (!ld_busy) @(negedge clk);
        // Wait for the FIRST write rather than guessing a clock count: the
        // header read alone is 21 SPI bytes, about 340 clocks, so a fixed
        // 400 landed before the copy had begun and the check failed on the
        // bench's timing rather than the DUT's behaviour.
        w = 0;
        while (writes == 0 && w < 4000) begin @(negedge clk); w = w + 1; end
        chk("copy started",  {31'd0, (writes > 0)}, 32'd1);
        repeat (40) @(negedge clk);           // a few more words in
        prog_det = 1'b1;
        w = 0;
        while (!ld_done && w < 4000) begin @(negedge clk); w = w + 1; end
        chk("aborted, not hung",  {31'd0, ld_done},      32'd1);
        chk("ld_ok low",          {31'd0, ld_ok},        32'd0);
        chk("FAIL_PROG",          {29'd0, ld_fail_code}, {29'd0, FAIL_PROG});
        chk("reset released",     {31'd0, ld_busy},      32'd0);
        prog_det = 1'b0; enable = 1'b0;
        repeat (4) @(negedge clk);

        $display("");
        if (errors == 0 && u_flash.errors == 0)
            $display("tb_rom_loader: ALL PASS (%0d checks)", checks);
        else
            $display("tb_rom_loader: === %0d error(s) === (%0d checks, %0d from the flash model)",
                     errors + u_flash.errors, checks, u_flash.errors);
        $finish;
    end

    // Corrupt one shadow word as it is written, to exercise the read-back.
    reg force_corrupt = 1'b0;
    always @(posedge clk)
        if (force_corrupt && sd_req && sd_ack && sd_we && sd_addr == SHADOW + 24'd3)
            shadow[3] <= sd_wdata ^ 16'h0040;

    initial begin
        #200_000_000;
        $display("  FAIL  timeout -- the loader never reached ld_done");
        $finish;
    end

endmodule
