// SPDX-License-Identifier: GPL-2.0-only
/*
 * SPI SD card controller
 *
 * Copyright (C) 2025 Niklas Ekström
 */
module sdcard(
    input wire C100M,
    input wire CLKCPU,
    input wire RESET_n,
    input wire [4:1] ADDR,
    input wire ACCESS,
    input wire RW_n,
    input wire UDS_n,
    input wire LDS_n,
    input wire AS_CPU_n,
    input wire DS_n,
    input wire [15:0] D_IN,
    input wire MISO,
    input wire CD_n,
    input wire CPU_SPEED_SWITCH,
    output wire DATA_OE,
    output wire INT2_n,
    output wire SS_n,
    output wire SCLK,
    output wire MOSI,
    output wire DTACK_n,
    output reg [15:0] DATA_OUT
);

// Register addresses
localparam ADDR_CLKDIV = 0;
localparam ADDR_SLAVE_SEL = 1;
localparam ADDR_CARD_DET = 2;
localparam ADDR_STATUS = 3;
localparam ADDR_SHIFT_CTRL = 4;
localparam ADDR_INTREQ = 5;
localparam ADDR_INTENA = 6;
localparam ADDR_INTACT = 7;

wire wr_access = ACCESS && !DS_n && !RW_n;
wire rd_access = ACCESS && !DS_n && RW_n;

assign DATA_OE = rd_access;

// ---------------------------------------------------------------------------
// CPU BUS HANDSHAKE  (fix from LIV2, ported to this port naming)
//
// The CPU's accesses used to be turned into strobes by an edge detector on
// rd_access/wr_access in the 100 MHz domain. Those are combinational from pins
// that reach the FPGA by different routes, and a bounce within one bus cycle
// was seen as a second 0->1 edge: a second strobe. On a read that popped the
// RX CPU buffer twice and latched DATA_OUT twice, handing the CPU a stale byte
// from the FIFO RAM (rx_fifo_q is ram[rd_ptr] even when the FIFO is empty); on
// a write it loaded the TX buffer twice.
//
// Instead, bus cycles are taken in the CPU clock domain. The 68000's bus is
// synchronous to CLKCPU: AS and DS change a fixed delay after a clock edge, so
// sampling them on the next edge sees them settled. cyc_taken only clears when
// AS is sampled negated, which the 68000 guarantees between cycles and never
// does within one, so each bus cycle makes exactly one request.
//
// The request crosses to the 100 MHz domain as a toggle, which is exactly one
// edge however it is sampled, with the address, byte strobes and write data
// registered on the same CPU edge and held until the next request.
// ---------------------------------------------------------------------------

reg        cyc_taken = 1'b0;
reg        rd_req_t  = 1'b0;          // toggles once per register read
reg        wr_req_t  = 1'b0;          // toggles once per register write
reg  [4:1] req_addr  = 4'd0;
reg        req_uds_n = 1'b1;
reg        req_lds_n = 1'b1;
reg [15:0] req_data  = 16'd0;

wire take_req = !cyc_taken && ACCESS && !DS_n;

always @(posedge CLKCPU) begin
    if (AS_CPU_n) begin
        cyc_taken <= 1'b0;
    end else if (take_req) begin
        cyc_taken <= 1'b1;
        req_addr  <= ADDR[4:1];
        req_uds_n <= UDS_n;
        req_lds_n <= LDS_n;
        req_data  <= D_IN;
        if (!RW_n)
            wr_req_t <= ~wr_req_t;
        else
            rd_req_t <= ~rd_req_t;
    end
end

// DTACK is asserted on a CPU clock edge and released combinationally when the
// access ends, so it can never reach into the next bus cycle.
//
// NOTE THE POLARITY: in this design CPU_SPEED_SWITCH 1 means TURBO, which is
// the opposite of LIV2's tree. main_top ties it to 0 for now.
//
//   7 MHz (0): no wait states, writes acknowledged early.
//   Turbo (1): two read wait states, writes acknowledged after capture.
wire [1:0] read_wait         = CPU_SPEED_SWITCH ? 2'd2 : 2'd0;
wire       write_early_dtack = !CPU_SPEED_SWITCH;

reg       dtack_q_n = 1'b1;
reg [1:0] rd_wait   = 2'd0;

always @(posedge CLKCPU) begin
    if (AS_CPU_n) begin
        dtack_q_n <= 1'b1;
        rd_wait   <= 2'd0;
    end else if (ACCESS && !RW_n) begin
        if (write_early_dtack || cyc_taken)
            dtack_q_n <= 1'b0;
    end else if (take_req) begin
        dtack_q_n <= (read_wait != 2'd0);
        rd_wait   <= 2'd1;
    end else if (cyc_taken && dtack_q_n) begin
        if (rd_wait == read_wait)
            dtack_q_n <= 1'b0;
        else
            rd_wait <= rd_wait + 2'd1;
    end
end

assign DTACK_n = dtack_q_n || !ACCESS;

reg [2:0] reset_sync;
reg reset_filtered;

always @(posedge C100M) begin
    reset_sync <= {reset_sync[1:0], !RESET_n};

    if (reset_sync[2] == reset_sync[1])
        reset_filtered <= reset_sync[2];
end

// One strobe per request: each toggle of rd_req_t / wr_req_t.
reg [2:0] wr_t_sync = 3'd0;
reg [2:0] rd_t_sync = 3'd0;

always @(posedge C100M) begin
    wr_t_sync <= {wr_t_sync[1:0], wr_req_t};
    rd_t_sync <= {rd_t_sync[1:0], rd_req_t};
end

wire wr_strobe = wr_t_sync[2] ^ wr_t_sync[1];
wire rd_strobe = rd_t_sync[2] ^ rd_t_sync[1];

// Card Detect (CD) handling
reg [2:0] cd_sync;
reg [19:0] cd_debounce_counter;
reg cd_stable;
reg cd_changed;

always @(posedge C100M) begin
    cd_sync <= {cd_sync[1:0], !CD_n};

    if (cd_sync[2] != cd_sync[1]) begin
        cd_debounce_counter <= 20'd1000000; // 10 milliseconds
    end else if (cd_debounce_counter == 20'd0) begin
        if (cd_stable != cd_sync[2]) begin
            cd_stable <= cd_sync[2];
            cd_changed <= 1'b1;
        end
    end else begin
        cd_debounce_counter <= cd_debounce_counter - 20'd1;
    end

    if (wr_strobe && req_addr == ADDR_INTREQ && req_data[0]) begin
        cd_changed <= 1'b0;
    end
end

// Interrupt handling
wire [15:0] int_req = {15'd0, cd_changed};
reg [15:0] int_ena;
wire [15:0] int_act = int_req & int_ena;

wire any_int_act = |int_act;

// INT2_n driver (Internal use only, not driving pin)
assign INT2_n = !(any_int_act);

always @(posedge C100M) begin
    if (reset_filtered) begin
        int_ena <= 16'd0;
    end else begin
        if (wr_strobe && req_addr == ADDR_INTENA) begin
            int_ena = req_data;
        end
    end
end

// Slave Select (SS) handling
reg slave_select;
assign SS_n = !slave_select;

always @(posedge C100M) begin
    if (reset_filtered) begin
        slave_select <= 1'b0;
    end else begin
        if (wr_strobe && req_addr == ADDR_SLAVE_SEL) begin
            slave_select = req_data[0];
        end
    end
end

// SPI shifting

// Max clk_div = 255 => min SCLK = 195 kHz
reg [7:0] clk_div;
reg [1:0] mode;
reg [12:0] new_rx_length;
reg set_rx_length;

// CPU TX/RX buffers
wire [15:0] tx_cb_data;
wire [7:0] tx_cb_q;
wire tx_cb_wr_byte;
wire tx_cb_wr_word;
wire tx_cb_fifo_has_space;
wire tx_cb_empty;
wire tx_cb_full;

wire [7:0] rx_cb_data;
wire [15:0] rx_cb_q;
wire rx_cb_fifo_has_data;
wire rx_cb_rd_byte;
wire rx_cb_rd_word;
wire rx_cb_empty;
wire rx_cb_full;

// FIFOs
wire [7:0] tx_fifo_data;
wire [7:0] tx_fifo_q;
wire [4:0] tx_fifo_used;
wire tx_fifo_full;
wire tx_fifo_empty;
wire tx_fifo_wr_req;
wire tx_fifo_rd_req;

wire [7:0] rx_fifo_data;
wire [7:0] rx_fifo_q;
wire [4:0] rx_fifo_used;
wire rx_fifo_full;
wire rx_fifo_empty;
wire rx_fifo_wr_req;
wire rx_fifo_rd_req;

// Shifter
wire [7:0] shifter_tx;
wire [7:0] shifter_rx;
wire shifter_tx_full;
wire shifter_rx_full;
wire shifter_tx_wr_req;
wire shifter_rx_rd_req;
wire shifter_busy;

// Connect cpu -> tx_cb -> tx_fifo -> shifter_tx
assign tx_cb_data = req_data;

assign tx_cb_wr_byte = wr_strobe && req_addr[4] && !req_uds_n && req_lds_n;
assign tx_cb_wr_word = wr_strobe && req_addr[4] && !req_uds_n && !req_lds_n;

assign tx_fifo_data = tx_cb_q;
assign tx_fifo_wr_req = !tx_fifo_full && !tx_cb_empty;
assign tx_cb_fifo_has_space = !tx_fifo_full;

assign shifter_tx = tx_fifo_q;
assign shifter_tx_wr_req = !shifter_tx_full && !tx_fifo_empty;
assign tx_fifo_rd_req = !shifter_tx_full && !tx_fifo_empty;

// Connect shifter_rx -> rx_fifo -> rx_cb -> cpu
assign rx_fifo_data = shifter_rx;
assign rx_fifo_wr_req = shifter_rx_full && !rx_fifo_full;
assign shifter_rx_rd_req = shifter_rx_full && !rx_fifo_full;

assign rx_cb_data = rx_fifo_q;
assign rx_fifo_rd_req = !rx_cb_full && !rx_fifo_empty;
assign rx_cb_fifo_has_data = !rx_fifo_empty;

assign rx_cb_rd_byte = rd_strobe && req_addr[4] && !req_uds_n && req_lds_n;
assign rx_cb_rd_word = rd_strobe && req_addr[4] && !req_uds_n && !req_lds_n;

tx_cpu_buf tx_cb(
    .clk(C100M),
    .reset(reset_filtered),
    .wr_byte(tx_cb_wr_byte),
    .wr_word(tx_cb_wr_word),
    .fifo_has_space(tx_cb_fifo_has_space),
    .data(tx_cb_data),
    .q(tx_cb_q),
    .empty(tx_cb_empty),
    .full(tx_cb_full)
);

rx_cpu_buf rx_cb(
    .clk(C100M),
    .reset(reset_filtered),
    .fifo_has_data(rx_cb_fifo_has_data),
    .rd_byte(rx_cb_rd_byte),
    .rd_word(rx_cb_rd_word),
    .data(rx_cb_data),
    .q(rx_cb_q),
    .empty(rx_cb_empty),
    .full(rx_cb_full)
);

fifo tx_fifo(
    .clk(C100M),
    .sclr(reset_filtered),
    .rdreq(tx_fifo_rd_req),
    .wrreq(tx_fifo_wr_req),
    .data(tx_fifo_data),
    .q(tx_fifo_q),
    .usedw(tx_fifo_used),
    .empty(tx_fifo_empty),
    .full(tx_fifo_full)
);

fifo rx_fifo(
    .clk(C100M),
    .sclr(reset_filtered),
    .rdreq(rx_fifo_rd_req),
    .wrreq(rx_fifo_wr_req),
    .data(rx_fifo_data),
    .q(rx_fifo_q),
    .usedw(rx_fifo_used),
    .empty(rx_fifo_empty),
    .full(rx_fifo_full)
);

shifter shifter_inst(
    .clk(C100M),
    .reset(reset_filtered),

    .clk_div(clk_div),
    .mode(mode),

    .new_rx_length(new_rx_length),
    .set_rx_length(set_rx_length),

    .wr_req(shifter_tx_wr_req),
    .rd_req(shifter_rx_rd_req),

    .data_in(shifter_tx),
    .data_out(shifter_rx),

    .in_full(shifter_tx_full),
    .out_full(shifter_rx_full),

    .busy(shifter_busy),

    .MISO(MISO),
    .MOSI(MOSI),
    .SCLK(SCLK)
);

always @(posedge C100M) begin
    if (reset_filtered) begin
        mode <= 2'd0;
        set_rx_length <= 1'b0;
    end else begin
        set_rx_length <= 1'b0;

        if (wr_strobe && req_addr == ADDR_CLKDIV) begin
            clk_div <= req_data[7:0];
        end

        if (wr_strobe && req_addr == ADDR_SHIFT_CTRL) begin
            mode <= req_data[15:14];
            new_rx_length <= req_data[12:0];
            set_rx_length <= 1'b1;
        end
    end
end

wire [5:0] tx_fifo_len = {tx_fifo_full, tx_fifo_used};
wire [5:0] rx_fifo_len = {rx_fifo_full, rx_fifo_used};

wire [5:0] tx_cb_len = tx_cb_empty ? 6'd0 : (tx_cb_full ? 6'd2 : 6'd1);
wire [5:0] rx_cb_len = rx_cb_empty ? 6'd0 : (rx_cb_full ? 6'd2 : 6'd1);

wire [5:0] tx_len = tx_fifo_len + tx_cb_len;
wire [5:0] rx_len = rx_fifo_len + rx_cb_len;

wire tx_atleast_half_empty = tx_len < 6'd16;
wire rx_atleast_half_full = rx_len >= 6'd16;

wire [15:0] status = {9'd0, shifter_busy, tx_atleast_half_empty, rx_atleast_half_full, tx_cb_full, tx_cb_empty, rx_cb_full, rx_cb_empty};

// Latch data for CPU reads
always @(posedge C100M) begin
    if (rd_strobe) begin
        case (req_addr)
            ADDR_CLKDIV: DATA_OUT <= {8'd0, clk_div};
            ADDR_SLAVE_SEL: DATA_OUT <= {15'd0, slave_select};
            ADDR_CARD_DET: DATA_OUT <= {15'd0, cd_stable};
            ADDR_STATUS: DATA_OUT <= status;
            ADDR_SHIFT_CTRL: DATA_OUT <= 16'd0;
            ADDR_INTREQ: DATA_OUT <= int_req;
            ADDR_INTENA: DATA_OUT <= int_ena;
            ADDR_INTACT: DATA_OUT <= int_act;
            default: DATA_OUT <= rx_cb_q;
        endcase
    end
end

endmodule
