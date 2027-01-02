// ============================================================================
// rom_loader.v -- copy a Kickstart image from U9 into the SDRAM shadow
//
// Runs once, during the reset window, before the 68000 has fetched anything.
// On success it sets maprom_active and the machine boots the shadow. On ANY
// failure it leaves mapROM off and the machine boots the socketed ROM, which
// is the whole safety story: a blank U9, a half-written image or a power cut
// mid-erase all come up working rather than unbootable.
//
// THE FLASH IMAGE HEADER, at offset 0 of U9
//
//   0   4  magic, 'S' 'F' '2' 'K' = 5346324B
//   4   4  image length in bytes: 00080000 (512 KB) or 00100000 (1 MB)
//   8   4  flash byte offset of bank 0
//   12  4  rotate-add checksum of the whole image
//   16     reserved, must be zero
//
// The length is the ONLY thing that decides whether bank 1 is shadowed. On
// A500/A2000 the extended ROM's address is fixed at $E00000, so there is
// nothing else to declare -- and declaring it rather than inferring it is what
// stops a 512 KB image from having its own copy mapped into extended-ROM
// space, where exec would scan it and find a second set of ROMTAGs.
//
// WHY THE CHECKSUM IS A ROTATE-ADD AND NOT A SUM
//
// Lifted deliberately from base64's maprom.c, whose comment says it best: a
// plain sum of longwords "would not notice a copy that landed in the wrong
// order, which is exactly the sort of address-mapping mistake this is here to
// catch". s = ((s << 1) | (s >> 31)) + word. One rotate and one add, so it
// costs nothing in hardware, and the tool and the gateware compute the same
// number over the same bytes.
//
// AND WHY IT IS COMPUTED TWICE
//
// Once over the SPI stream, which proves the flash read was clean, and again
// by reading the shadow back THROUGH the SDRAM, which proves the copy landed
// where it was supposed to. The second pass is the one that catches an
// address-mapping bug, and it is nearly free: about 18 ms of SDRAM reads
// against 49-98 ms of SPI. base64's switch_and_verify does the same thing in
// software, re-checksumming through the mapping before committing.
//
// TIMING, AND WHY ld_busy EXISTS
//
// 512 KB over single-bit SPI at 85.909 MHz is 8 SCLK per byte, so
// 524,288 x 8 / 85.909 MHz = 48.8 ms. A 1 MB image is 97.7 ms, and the
// read-back adds ~18 ms: about 116 ms worst case. bus_arbiter holds the Amiga
// in reset for 150 ms, of which SDRAM init takes 100 us and the BIST sweep
// about 3 ms -- so it fits, with roughly 31 ms to spare.
//
// That is too little margin to rely on. ld_busy is asserted for the whole
// operation so bus_arbiter can hold reset until the loader is actually
// finished, instead of the copy racing a fixed timer. Reset then releases at
// max(150 ms, loader done) and the margin question disappears. Wire it in --
// do not leave ld_busy unconnected and hope.
//
// Fast Read (0Bh) IS MANDATORY, NOT A PREFERENCE. Read Data (03h) is rated to
// 50 MHz on this part and SCLK here is 85.909 MHz. 03h would return corrupt
// data in a way that varies by part and temperature. w25q16_model.v fails the
// bench if 03h is used above its limit, which is the only reason that mistake
// cannot reach silicon quietly.
// ============================================================================

module rom_loader #(
    // Shadow base, as a word address. 0x400000 words = 8 MB, just above the
    // fast RAM, and 0x80000 words = 1 MB covers both banks.
    parameter [23:0] SHADOW_BASE = 24'h400000,
    parameter [31:0] MAGIC       = 32'h5346324B,   // 'SF2K'
    parameter [7:0]  SPI_DIV     = 8'd0,           // 0 -> 85.909 MHz
    // One bank, in bytes. The real value is 512 KB and nothing but a bench
    // should change it -- a full-size bank is 8.4 million clocks of SPI, about
    // half a minute of simulation EACH, so tb_rom_loader shrinks it to
    // exercise every state and the checksum in milliseconds. The timing
    // argument in the header is arithmetic over the real figure, not something
    // the bench measures.
    parameter [31:0] BANK_BYTES  = 32'h00080000
)(
    input  wire        clk,
    input  wire        reset,

    // ---- enable -----------------------------------------------------------
    input  wire        enable,          // JP3 fitted (active high here; main_top inverts)
    input  wire        sdram_ready,     // sdram_ctrl init_done / ready
    input  wire        prog_det,        // programmer attached: do not touch U9

    // ---- SPI port ---------------------------------------------------------
    output reg         spi_sel_flash,
    output reg  [7:0]  spi_tx_byte,
    output reg         spi_tx_start,
    input  wire [7:0]  spi_rx_byte,
    input  wire        spi_rx_valid,
    input  wire        spi_busy,
    output wire [7:0]  spi_clk_div,

    // ---- SDRAM client -----------------------------------------------------
    output reg         sd_req,
    output reg         sd_we,
    output reg         sd_wr_valid,
    output reg  [23:0] sd_addr,
    output reg  [15:0] sd_wdata,
    output reg  [1:0]  sd_byte_en,
    input  wire        sd_ack,
    input  wire [15:0] sd_rdata_q,   // ALREADY registered into clk_sys by the parent

    // ---- result -----------------------------------------------------------
    output reg         ld_busy,         // hold reset while this is high
    output reg         ld_done,
    output reg         ld_ok,           // 1 = image valid and in the shadow
    output reg  [2:0]  ld_fail_code     // why it gave up; see FAIL_* below
);

    assign spi_clk_div = SPI_DIV;

    localparam [7:0] CMD_FASTREAD = 8'h0B;

    localparam [2:0] FAIL_NONE   = 3'd0,
                     FAIL_MAGIC  = 3'd1,   // header magic wrong (blank U9 reads FF)
                     FAIL_LENGTH = 3'd2,   // length neither 512 KB nor 1 MB
                     FAIL_STREAM = 3'd3,   // checksum over the SPI stream differs
                     FAIL_SHADOW = 3'd4,   // read-back through SDRAM differs
                     FAIL_PROG   = 3'd5;   // programmer attached, did not start

    localparam [4:0] S_IDLE     = 5'd0,  S_HDR_CMD  = 5'd1,  S_HDR_RD   = 5'd2,
                     S_HDR_CHK  = 5'd3,  S_BNK_CMD  = 5'd4,  S_BNK_LO   = 5'd5,
                     S_BNK_HI   = 5'd6,  S_WR_REQ   = 5'd7,  S_WR_WAIT  = 5'd8,
                     S_BNK_NEXT = 5'd9,  S_VF_REQ   = 5'd10, S_VF_WAIT  = 5'd11,
                     S_VF_NEXT  = 5'd12, S_FINISH   = 5'd13,
                     S_VF_ACC   = 5'd14, S_BNK_CHK  = 5'd15,
                     S_VF_CHK   = 5'd16,
                     // One settle cycle for the parent's SECOND crossing
                     // stage. main_top captures rdata into sd_rdata_cap and
                     // then into sd_rdata_q, so the word the ack cycle carried
                     // is in sd_rdata_q one cycle later than it used to be.
                     S_VF_DLY   = 5'd17;

    reg [4:0]  state = S_IDLE;

    // Command/address sequencing for a Fast Read: 0Bh, A23-16, A15-8, A7-0,
    // dummy. Five bytes, then the data streams.
    reg [2:0]  cmd_i   = 3'd0;
    reg [23:0] flash_a = 24'd0;

    // The header arrives as four big-endian longwords. An indexed array
    // hdr[0:3] was the obvious way to hold them and was the wrong one: line
    // 285 read AND wrote it at hdr_i[1:0], which synthesises as a 24-bit 4:1
    // read mux feeding a 32-bit 4:1 write demux, and that mux then reached
    // flash_a through the bank-base load -- eleven paths at -0.020 ns.
    //
    // Instead ONE shift register assembles the bytes, and each completed
    // longword is latched into its own named register. Every destination has
    // a single data source (hdr_w) and differs only in its enable, so the
    // case below is a two-input enable decode, not a 32-bit data demux.
    //
    // The magic and length tests are made HERE, at latch time, so only single
    // bits travel into S_HDR_CHK. Comparing stored 32-bit values later is what
    // put a comparator on the critical path twice now.
    reg [31:0] hdr_sr   = 32'd0;      // byte assembly
    reg        magic_ok = 1'b0;
    reg        len_ok   = 1'b0;
    reg [3:0]  hdr_i   = 4'd0;
    reg [1:0]  hdr_b   = 2'd0;

    // is_1m, magic_ok and len_ok replace every 32-bit header comparison.
    // img_len itself was assigned and never read -- 32 dead flops, which is
    // why Quartus folded the comparisons onto hdr[1] in the first place.
    reg        is_1m     = 1'b0;     // image is two banks
    reg [23:0] img_base  = 24'd0;     // only the low 24 bits are ever used
    reg [31:0] img_sum   = 32'd0;     // from the header
    reg [31:0] run_sum   = 32'd0;     // accumulated

    // run_sum != img_sum, REGISTERED. Compared inline it was a 32-bit
    // comparator whose result reached run_sum's own clock enable through the
    // next-state logic -- five levels, 5.780 ns, 62% interconnect, eleven
    // paths at -0.083 ns:
    //   run_sum[15] -> Equal6~8 -> Equal6~9 -> Equal6~20 -> Selector52~0
    //               -> run_sum[22]~40 -> run_sum[15]|ena
    // It was always there; the hdr array's paths were simply worse and hid it.
    //
    // Registered, it trails run_sum by one cycle, so each compare site spends
    // one state letting it catch up. That is two extra clocks per bank on a
    // copy that takes 50-100 ms.
    reg        sum_bad   = 1'b1;      // pessimistic until proven equal
    reg [31:0] word32    = 32'd0;     // four-byte assembly for the checksum
    reg [1:0]  sum_b     = 2'd0;

    reg [23:0] wr_addr   = 24'd0;     // word address into the shadow
    reg [19:0] bytes_left = 20'd0;
    reg [15:0] word16    = 16'd0;
    reg        bank1     = 1'b0;      // 0 = bank 0, 1 = extended ROM bank

    reg [19:0] vf_left   = 20'd0;
    reg [23:0] vf_addr   = 24'd0;

    // sd_rdata_q ARRIVES ALREADY REGISTERED. The parent owns the clk_cap ->
    // clk_sys crossing; this module never touches clk_cap data.
    //
    // sdram_ctrl captures rdata on clk_cap (240 deg) with an UNCONDITIONAL pad
    // register, so any clk_sys flop fed from it gets a (360-240)/360 * 5.820 =
    // 1.94 ns setup window, not a period. The first version fed sd_rdata into
    // the 32-bit rotate-add directly: -3.754 ns, TNS -116. A local rd_q flop
    // fixed the arithmetic but kept the crossing INSIDE this module, where
    // run_sum and word32 pulled it away from the DQ pads -- the fitter put it
    // at X7_Y3 while rdata sat at X3_Y0, 1.008 ns of route in a 1.94 ns
    // window, and it failed at -0.147.
    //
    // Hoisting the flop to the parent removes the competing pull: there it has
    // one input and one output and nothing else to be near. The latency is
    // unchanged -- S_VF_ACC already runs the cycle after ack, which is exactly
    // the cycle the parent's copy is valid.
    //
    // NOTE no multicycle exception is available here, now or later. rdata is
    // overwritten on EVERY clk_cap edge, so -setup 2 would promise two periods
    // of settling on a signal that does not survive one, and would mask real
    // corruption instead of reporting it. sdram_ctrl.v:278 states the rule:
    // rdata must be read in the cycle ack is high.

    // rotate left 1 then add -- base64's sum_bank, bit for bit
    function [31:0] rot_add;
        input [31:0] s;
        input [31:0] v;
        begin rot_add = {s[30:0], s[31]} + v; end
    endfunction

    // The longword completing on this byte. Only meaningful under
    // spi_rx_valid, which is the only place it is read.
    wire [31:0] hdr_w    = {hdr_sr[23:0], spi_rx_byte};

    wire [31:0] len_512k = BANK_BYTES;           // one bank
    wire [31:0] len_1m   = BANK_BYTES << 1;      // both banks

    task spi_send(input [7:0] b);
        begin
            spi_tx_byte  <= b;
            spi_tx_start <= 1'b1;
        end
    endtask

    always @(posedge clk) begin
        if (reset) begin
            state         <= S_IDLE;
            spi_sel_flash <= 1'b0;
            spi_tx_start  <= 1'b0;
            sd_req        <= 1'b0;
            sd_we         <= 1'b0;
            sd_wr_valid   <= 1'b0;
            sd_byte_en    <= 2'b11;
            ld_busy       <= 1'b0;
            ld_done       <= 1'b0;
            ld_ok         <= 1'b0;
            ld_fail_code  <= FAIL_NONE;
            cmd_i         <= 3'd0;
            hdr_i         <= 4'd0;
            hdr_b         <= 2'd0;
            hdr_sr        <= 32'd0;
            magic_ok      <= 1'b0;
            len_ok        <= 1'b0;
            sum_b         <= 2'd0;
            run_sum       <= 32'd0;
            sum_bad       <= 1'b1;
            bank1         <= 1'b0;
            is_1m         <= 1'b0;
        end else if (ld_busy && prog_det) begin
            // A programmer appeared MID-COPY. spi_port releases the bus the
            // moment PROG_DET asserts and refuses every transfer after that,
            // so rx_valid stops arriving and the state machine would wait for
            // it forever -- holding reset through ld_busy, with the machine
            // never booting at all. Found by mutation testing: removing the
            // PROG_DET check in S_IDLE did not make the loader do the wrong
            // thing, it made it deadlock, which is worse.
            //
            // Abort instead. The shadow is half-filled, so mapROM must stay
            // off; FAIL_PROG says why.
            spi_sel_flash <= 1'b0;
            sd_req        <= 1'b0;
            sd_wr_valid   <= 1'b0;
            ld_busy       <= 1'b0;
            ld_done       <= 1'b1;
            ld_ok         <= 1'b0;
            ld_fail_code  <= FAIL_PROG;
            state         <= S_IDLE;
        end else begin
            spi_tx_start <= 1'b0;          // one-clock pulse

            // Unconditional, like sdram_ctrl's ref_go: a blanket assignment
            // keeps the comparator out of every state's next-state logic. It
            // trails run_sum by one cycle, which S_BNK_CHK and S_VF_CHK absorb.
            sum_bad <= (run_sum != img_sum);

            case (state)
                // ------------------------------------------------------------
                S_IDLE: begin
                    if (enable && sdram_ready && !ld_done) begin
                        if (prog_det) begin
                            // A programmer owns U9. Do not contend for it, and
                            // do not map a shadow that was never filled.
                            ld_done      <= 1'b1;
                            ld_ok        <= 1'b0;
                            ld_fail_code <= FAIL_PROG;
                        end else begin
                            ld_busy       <= 1'b1;
                            spi_sel_flash <= 1'b1;
                            flash_a       <= 24'd0;     // header lives at 0
                            cmd_i         <= 3'd0;
                            hdr_i         <= 4'd0;
                            hdr_b         <= 2'd0;
                            magic_ok      <= 1'b0;   // never inherit a pass
                            len_ok        <= 1'b0;
                            state         <= S_HDR_CMD;
                        end
                    end
                end

                // ---- read the 16-byte header -------------------------------
                // The transition to the data phase happens when cmd_i has
                // reached 5 AND the port is idle -- that is, once the dummy
                // byte's own transfer has finished. Moving on in the same
                // cycle the dummy is SENT makes its rx_valid look like the
                // first data byte and shifts the entire image by one.
                S_HDR_CMD: if (!spi_busy && !spi_tx_start) begin
                    if (cmd_i == 3'd5) begin
                        state <= S_HDR_RD;
                    end else begin
                        case (cmd_i)
                            3'd0: spi_send(CMD_FASTREAD);
                            3'd1: spi_send(flash_a[23:16]);
                            3'd2: spi_send(flash_a[15:8]);
                            3'd3: spi_send(flash_a[7:0]);
                            3'd4: spi_send(8'h00);      // dummy
                            default: ;
                        endcase
                        cmd_i <= cmd_i + 3'd1;
                    end
                end

                S_HDR_RD: begin
                    if (spi_rx_valid) begin
                        hdr_sr <= hdr_w;
                        if (hdr_b == 2'd3) begin
                            hdr_b <= 2'd0;
                            case (hdr_i[1:0])
                                2'd0: magic_ok <= (hdr_w == MAGIC);
                                2'd1: begin
                                          len_ok <= (hdr_w == len_512k) ||
                                                    (hdr_w == len_1m);
                                          is_1m  <= (hdr_w == len_1m);
                                      end
                                2'd2: img_base <= hdr_w[23:0];
                                2'd3: img_sum  <= hdr_w;
                            endcase
                            if (hdr_i == 4'd3) state <= S_HDR_CHK;
                            else               hdr_i <= hdr_i + 4'd1;
                        end else begin
                            hdr_b <= hdr_b + 2'd1;
                        end
                    end else if (!spi_busy && !spi_tx_start) begin
                        spi_send(8'h00);                // clock the next byte out
                    end
                end

                S_HDR_CHK: begin
                    spi_sel_flash <= 1'b0;              // end the header read
                    if (!magic_ok) begin
                        // Blank flash reads FF FF FF FF, which lands here.
                        ld_fail_code <= FAIL_MAGIC;
                        state        <= S_FINISH;
                    end else if (!len_ok) begin
                        ld_fail_code <= FAIL_LENGTH;
                        state        <= S_FINISH;
                    end else begin
                        bank1      <= 1'b0;
                        run_sum    <= 32'd0;
                        sum_b      <= 2'd0;
                        wr_addr    <= SHADOW_BASE;
                        bytes_left <= BANK_BYTES[19:0]; // one bank
                        flash_a    <= img_base;     // plain copy, no adder
                        cmd_i      <= 3'd0;
                        state      <= S_BNK_CMD;
                    end
                end

                // ---- copy a bank -------------------------------------------
                S_BNK_CMD: begin
                    spi_sel_flash <= 1'b1;
                    if (!spi_busy && !spi_tx_start) begin
                        if (cmd_i == 3'd5) begin
                            state <= S_BNK_LO;          // dummy has completed
                        end else begin
                            case (cmd_i)
                                3'd0: spi_send(CMD_FASTREAD);
                                3'd1: spi_send(flash_a[23:16]);
                                3'd2: spi_send(flash_a[15:8]);
                                3'd3: spi_send(flash_a[7:0]);
                                3'd4: spi_send(8'h00);  // dummy
                                default: ;
                            endcase
                            cmd_i <= cmd_i + 3'd1;
                        end
                    end
                end

                // The ROM is big-endian 16-bit: the FIRST byte out of the
                // flash is the HIGH half of the word. Getting this backwards
                // produces a byte-swapped Kickstart, which fails in a way that
                // looks like anything but an endianness bug.
                S_BNK_LO: begin
                    if (spi_rx_valid) begin
                        word16[15:8] <= spi_rx_byte;
                        word32       <= {word32[23:0], spi_rx_byte};
                        state        <= S_BNK_HI;
                    end else if (!spi_busy && !spi_tx_start) begin
                        spi_send(8'h00);
                    end
                end

                S_BNK_HI: begin
                    if (spi_rx_valid) begin
                        word16[7:0] <= spi_rx_byte;
                        word32      <= {word32[23:0], spi_rx_byte};
                        // sum_b counts WORDS. A longword is two of them, and
                        // word32 is complete on the odd one. Counting bytes
                        // here instead would accumulate every 8 bytes, which
                        // still produces a stable checksum -- just not the one
                        // base64's sum_bank computes, so the tool and the
                        // gateware would disagree forever.
                        if (sum_b[0])
                            run_sum <= rot_add(run_sum, {word32[23:0], spi_rx_byte});
                        sum_b <= sum_b + 2'd1;
                        state <= S_WR_REQ;
                    end else if (!spi_busy && !spi_tx_start) begin
                        spi_send(8'h00);
                    end
                end

                S_WR_REQ: begin
                    sd_addr     <= wr_addr;
                    sd_wdata    <= word16;
                    sd_we       <= 1'b1;
                    sd_wr_valid <= 1'b1;
                    sd_byte_en  <= 2'b11;
                    sd_req      <= 1'b1;
                    state       <= S_WR_WAIT;
                end

                S_WR_WAIT: if (sd_ack) begin
                    sd_req      <= 1'b0;
                    sd_wr_valid <= 1'b0;
                    wr_addr     <= wr_addr + 24'd1;
                    bytes_left  <= bytes_left - 20'd2;
                    state       <= (bytes_left <= 20'd2) ? S_BNK_NEXT : S_BNK_LO;
                end

                S_BNK_NEXT: begin
                    spi_sel_flash <= 1'b0;              // close this bank's read
                    if (!bank1 && is_1m) begin
                        // Bank 1 is shadowed ONLY for a 1 MB image. A 512 KB
                        // image leaves $E00000 unclaimed, so it falls through
                        // as it does on a stock machine.
                        bank1      <= 1'b1;
                        bytes_left <= BANK_BYTES[19:0];
                        flash_a    <= img_base + BANK_BYTES[23:0];
                        cmd_i      <= 3'd0;
                        state      <= S_BNK_CMD;
                    end else begin
                        // This state IS the settle cycle for sum_bad: the bank
                        // branch above makes no comparison, so only the path
                        // that checks needs to wait.
                        state <= S_BNK_CHK;
                    end
                end

                S_BNK_CHK: begin
                    if (sum_bad) begin
                        ld_fail_code <= FAIL_STREAM;
                        state        <= S_FINISH;
                    end else begin
                        run_sum <= 32'd0;
                        sum_b   <= 2'd0;
                        vf_addr <= SHADOW_BASE;
                        // Words, not bytes: one bank is BANK_BYTES/2 words.
                        vf_left <= is_1m ? BANK_BYTES[19:0]
                                         : {1'b0, BANK_BYTES[19:1]};
                        state   <= S_VF_REQ;
                    end
                end

                // ---- read back THROUGH the SDRAM ---------------------------
                S_VF_REQ: begin
                    sd_addr     <= vf_addr;
                    sd_we       <= 1'b0;
                    sd_wr_valid <= 1'b0;
                    sd_req      <= 1'b1;
                    state       <= S_VF_WAIT;
                end

                S_VF_WAIT: if (sd_ack) begin
                    sd_req <= 1'b0;
                    state  <= S_VF_DLY;
                end

                // sd_rdata_cap has the word now; sd_rdata_q gets it on the next
                // edge. Burning a cycle here is what buys the parent's capture
                // flop the freedom to sit at the DQ pads -- see the crossing
                // comment in main_top.v. Do NOT collapse this back into
                // S_VF_WAIT: that puts the 1.94 ns hop and the long haul to
                // run_sum back on one flop, which is the -0.111 ns path.
                S_VF_DLY: state <= S_VF_ACC;

                // The parent's clk_sys copy is valid THIS cycle: it holds what
                // sd_rdata carried during the ack cycle two gone.
                S_VF_ACC: begin
                    word32 <= {word32[15:0], sd_rdata_q};
                    if (sum_b[0])
                        run_sum <= rot_add(run_sum, {word32[15:0], sd_rdata_q});
                    sum_b   <= sum_b + 2'd1;
                    vf_addr <= vf_addr + 24'd1;
                    vf_left <= vf_left - 20'd1;
                    state   <= (vf_left <= 20'd1) ? S_VF_NEXT : S_VF_REQ;
                end

                S_VF_NEXT: state <= S_VF_CHK;   // settle cycle for sum_bad

                S_VF_CHK: begin
                    if (sum_bad) ld_fail_code <= FAIL_SHADOW;
                    state <= S_FINISH;
                end

                // ------------------------------------------------------------
                S_FINISH: begin
                    spi_sel_flash <= 1'b0;
                    sd_req        <= 1'b0;
                    ld_busy       <= 1'b0;
                    ld_done       <= 1'b1;
                    ld_ok         <= (ld_fail_code == FAIL_NONE);
                    state         <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
