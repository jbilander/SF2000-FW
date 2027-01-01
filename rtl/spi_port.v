// ============================================================================
// spi_port.v -- the U9 / RP2354A SPI bus on Spitfire 2000 rev 3A
//
// THIS IS NOT THE SD CARD'S SPI MASTER. The SD card has its own pins
// (SD_CLK, SD_MOSI, SD_MISO, SD_D1, SD_D2, SD_CD) and its own master,
// rtl/shifter.v by Niklas Ekstrom, which is proven on rev 2B and on base64.
// That one is on its way to becoming a 4-bit SDIO engine, where MOSI/MISO
// stop existing and CMD/DAT0-3 take over. Deriving the flash loader from a
// module that is about to be rewritten underneath it would couple two
// unrelated schedules, so this bus gets a master of its own.
//
// WHAT IS ON THIS BUS
//   U9   W25Q16JVSNIQ, 2 MB SPI NOR      SS_W25Q16 (B16)
//   U16  RP2354A, as an SPI slave        SS_RP2354 (A17)
//   shared                               SCLK (B17), MOSI (C17), MISO (B18)
//   J15  external programmer for U9      PROG_DET (D12)
//
// MODE 0 ONLY, which is what both devices want. SCLK idles low, MOSI changes
// on the falling edge, MISO is sampled at the END of the high phase -- the
// latest moment available, so the slave gets the whole phase to settle. That
// sampling choice is copied deliberately from shifter.v, where it is correct.
//
// CLOCK RATE. SCLK = clk / (2 * (clk_div + 1)), clk being clk_sys at
// 171.818182 MHz:
//
//     clk_div  0 -> 85.909 MHz     the target for bulk reads
//     clk_div  1 -> 42.955 MHz     bring-up, and comfortable for MISO
//     clk_div  7 -> 10.739 MHz
//
// 85.909 MHz is inside the W25Q16JV's 133 MHz ceiling for Fast Read (0Bh) but
// nearly DOUBLE the 50 MHz ceiling for plain Read Data (03h). Use 0Bh. It
// costs one dummy byte and nothing else, and w25q16_model.v fails the bench
// if this rule is broken, because the failure on silicon is temperature- and
// part-dependent data corruption rather than anything that looks like a bug.
//
// The RP2354A as an SPI slave will not take 85.909 MHz. clk_div is an input,
// not a parameter, precisely so the client can lower it before selecting
// SS_RP2354 and raise it again for flash work.
//
// PROG_DET IS ASYMMETRIC, AND THAT IS NOT AN OVERSIGHT
//
// R23 is a 10k pull-DOWN, so PROG_DET idles low and reads HIGH when a
// programmer is plugged into J15. The header's job, in the hardware README's
// words, is that it "tells the FPGA that a programmer is attached so it
// releases the bus". Releasing it means:
//
//   SCLK, MOSI, SS_W25Q16   tristate. The programmer drives CS0/SCK/MOSI and
//                           would be fighting the FPGA otherwise.
//   SS_RP2354               driven HIGH, actively, NOT tristated.
//
// The asymmetry comes straight from the BOM: RN3 and RN4 pull up the SD card
// lines, R14/R19/R21/R22/R24/R25 and RN1/RN2/RN5/RN6/RN7 cover everything
// else -- and NEITHER slave select has a pull-up. So a tristated SS_RP2354
// floats. With the programmer clocking U9 on the shared SCLK and MOSI, a
// floating select that settles low hands every one of those bytes to the
// RP2354A as well. Holding it high costs one pin's worth of drive and removes
// the failure mode entirely.
//
// ARBITRATION IS DELIBERATELY NOT HERE, YET
//
// Two clients will want this bus: the boot ROM loader, during the reset
// window, and a CPU register interface for sfflash and the RP2354A link
// afterwards. They cannot collide at boot -- the loader runs while the 68000
// is still in reset, so no software exists to ask. They can collide later,
// when sfflash writes U9 while RP2354A traffic is in flight.
//
// So the interface here is single-client, and a two-way mux with the loader
// hard-wired to higher priority goes IN FRONT of it when the second client
// exists. Building that mux now, against one real client and one imagined
// one, would be guessing at an interface. The port is shaped so it can be
// added without touching this file.
// ============================================================================

module spi_port (
    input  wire       clk,
    input  wire       reset,

    // ---- configuration ----------------------------------------------------
    input  wire [7:0] clk_div,        // SCLK = clk / (2*(clk_div+1))

    // ---- device select ----------------------------------------------------
    // Held across a whole transaction: a command, its address and its data are
    // one /CS-low period, and raising /CS between them aborts the command.
    // w25q16_model.v fails the bench if a command arrives without /CS having
    // been raised since the previous one, which catches the opposite mistake.
    input  wire       sel_flash,      // assert SS_W25Q16
    input  wire       sel_rp,         // assert SS_RP2354

    // ---- byte exchange ----------------------------------------------------
    input  wire [7:0] tx_byte,
    input  wire       tx_start,       // one-clock pulse
    output reg  [7:0] rx_byte,
    output reg        rx_valid,       // one-clock pulse, rx_byte is good
    output wire       busy,

    // ---- pins -------------------------------------------------------------
    output wire       sclk,
    output wire       mosi,
    input  wire       miso,
    output wire       ss_flash_n,
    output wire       ss_rp_n,
    input  wire       prog_det,       // high = programmer on J15
    output wire       bus_oe          // 0 = tristate sclk/mosi/ss_flash_n
);

    // PROG_DET is asynchronous -- a human pushing a header onto pins. Two
    // flops before it gates anything, or a metastable sample drives the bus
    // for a cycle against an attached programmer.
    reg [1:0] prog_s = 2'b00;
    always @(posedge clk) prog_s <= {prog_s[0], prog_det};
    wire prog_active = prog_s[1];

    assign bus_oe = ~prog_active;

    // ---- shift engine ------------------------------------------------------
    localparam [1:0] S_IDLE = 2'd0, S_RUN = 2'd1;

    reg [1:0] state    = S_IDLE;
    reg [7:0] sh       = 8'h00;
    reg [2:0] bitc     = 3'd0;
    reg [7:0] divc     = 8'd0;
    reg       sclk_r   = 1'b0;

    assign busy = (state != S_IDLE);
    assign sclk = sclk_r;
    assign mosi = sh[7];

    // Selects are active low and only ever assert while a device is selected
    // AND no programmer is attached. ss_rp_n is NOT gated by prog_active --
    // see the header: it must be driven high, not released.
    assign ss_flash_n = ~(sel_flash & ~prog_active);
    assign ss_rp_n    = ~(sel_rp    & ~prog_active);

    always @(posedge clk) begin
        if (reset) begin
            state    <= S_IDLE;
            sclk_r   <= 1'b0;
            bitc     <= 3'd0;
            divc     <= 8'd0;
            rx_valid <= 1'b0;
            rx_byte  <= 8'h00;
        end else begin
            rx_valid <= 1'b0;

            case (state)
                S_IDLE: begin
                    sclk_r <= 1'b0;
                    divc   <= 8'd0;
                    bitc   <= 3'd0;
                    // A transfer started while a programmer is attached would
                    // drive nothing (bus_oe is low) but would still consume
                    // the request and report rx_valid on garbage. Refusing it
                    // outright keeps busy meaningful.
                    if (tx_start && !prog_active) begin
                        sh    <= tx_byte;
                        state <= S_RUN;
                    end
                end

                S_RUN: begin
                    if (divc == clk_div) begin
                        divc <= 8'd0;
                        if (sclk_r) begin
                            // End of the high phase: sample MISO, then drop
                            // SCLK. Same edge relationship as shifter.v.
                            sh <= {sh[6:0], miso};
                            if (bitc == 3'd7) begin
                                rx_byte  <= {sh[6:0], miso};
                                rx_valid <= 1'b1;
                                state    <= S_IDLE;
                            end
                            bitc <= bitc + 3'd1;
                        end
                        sclk_r <= ~sclk_r;
                    end else begin
                        divc <= divc + 8'd1;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
