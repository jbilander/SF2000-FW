// ============================================================================
// w25q16_model.v -- behavioural W25Q16JVSNIQ, U9 on Spitfire 2000 rev 3A
//
// SIMULATION ONLY. Not synthesisable and not meant to be.
//
// WHAT THIS PART IS. 16 Mbit = 2M x 8 = 2,097,152 bytes, in 4 KB sectors or
// 64 KB blocks, programmed a 256-byte page at a time. JEDEC ID is EF 40 15:
// EF is Winbond, 40 is the JV memory type, 0x15 is the capacity exponent
// (2^21 bytes). Standard SPI plus Dual and Quad, of which rev 3A wires only
// IO0 (MOSI, C17) and IO1 (MISO, B18) -- enough for Dual later, never Quad.
//
// WHY THIS MODEL CHECKS THE CLOCK, WHICH IS HALF THE REASON IT EXISTS
//
// A behavioural slave that answers whatever it is asked lets the worst bug in
// this area through untouched: Read Data (03h) and Fast Read (0Bh) are NOT
// rated alike. 03h stops at F_MAX_SLOW_MHZ; 0Bh runs to F_MAX_FAST_MHZ.
// clk_sys is 171.818 MHz, so shifter.v at clk_div=0 gives 85.909 MHz SCLK --
// fine for 0Bh, nearly twice the limit for 03h. On silicon that returns
// corrupt data per-part and per-temperature, which is about the worst failure
// to debug there is. In a model with no rate check it works perfectly every
// time and the bug ships. So this measures the real SCLK period between
// rising edges and errors when the command in flight is being overclocked.
//
// It also errors on a command issued without /CS having been raised in
// between, and on a read running off the end of the array.
//
// THE BIT TIMING, BECAUSE AN OFF-BY-ONE HERE PASSES EVERY TEST
//
// Mode 0, as shifter.v drives it: posedge SCLK opens a bit's high phase, and
// the master samples MISO at the END of that phase, as it drives SCLK low.
// So for bit k the slave must have MISO valid for the whole of high phase k,
// and every update has to land at the posedge that OPENS the phase it is for.
//
// That is why obit is loaded to 7 when the data phase opens and then wraps
// 7 -> 0 on the first posedge of real data, rather than starting at 0:
//
//   posedge of last address bit : oreg <= byte0, obit <= 7, drive_q <= 1
//   posedge 8 (first data bit)  : obit 7 -> 0   ==> phase 8 shows oreg[7]
//   posedge 9                   : obit 0 -> 1   ==> phase 9 shows oreg[6]
//   ...
//   posedge 15                  : obit 6 -> 7   ==> phase 15 shows oreg[0]
//   posedge 16                  : obit 7 -> 0, oreg <= byte1
//
// Starting obit at 0 and incrementing would advance a bit early and shift the
// whole stream by one, which looks like working hardware with a wrong bit
// order and costs a day on the bench.
//
// WHAT IS NOT MODELLED, ON PURPOSE
//
// No output delay (tV). MISO changes on the same negedge the master samples
// at, and nonblocking semantics make the master read the pre-edge value. This
// bench therefore proves protocol and rate, NOT setup/hold at the pin -- it
// cannot catch a sample point that is too early in real silicon. The SDRAM
// benches model pin delay because the SDRAM path is marginal; this one does
// not, because SPI is clocked far below anything tight. Do not read a pass
// here as evidence about timing margin.
//
// Program and erase complete instantly and BUSY never sets, so a driver that
// forgets to poll BUSY passes here and hangs or corrupts on hardware.
// T_PROG_NS / T_ERASE_NS exist to switch that on once sfflash is real; until
// something actually programs the part in a bench, leaving them zero is the
// honest state rather than pretending to coverage that is not there.
//
// Also absent: Dual/Quad, SFDP, security registers, suspend/resume, WP#/SRP
// protection, power-up timing. None are on any path this board uses.
// ============================================================================
`timescale 1ns / 1ps

module w25q16_model #(
    parameter         MEM_FILE       = "",         // hex image, optional
    parameter integer SIZE_BYTES     = 2097152,    // 2 MB
    parameter real    F_MAX_SLOW_MHZ = 50.0,       // 03h Read Data
    parameter real    F_MAX_FAST_MHZ = 133.0,      // 0Bh Fast Read, 9Fh, 05h
    parameter integer T_PROG_NS      = 0,          // 0 = instant, see header
    parameter integer T_ERASE_NS     = 0,
    parameter         VERBOSE        = 1'b0
)(
    input  wire cs_n,
    input  wire sclk,
    input  wire mosi,
    output wire miso
);

    localparam [7:0] CMD_WREN     = 8'h06, CMD_WRDI    = 8'h04,
                     CMD_RDSR1    = 8'h05, CMD_READ    = 8'h03,
                     CMD_FASTREAD = 8'h0B, CMD_PP      = 8'h02,
                     CMD_SE4K     = 8'h20, CMD_BE64K   = 8'hD8,
                     CMD_CE_C7    = 8'hC7, CMD_CE_60   = 8'h60,
                     CMD_JEDEC    = 8'h9F;

    reg [7:0]  mem [0:SIZE_BYTES-1];

    integer    i;
    integer    errors  = 0;
    integer    cmds    = 0;

    reg [7:0]  cmd     = 8'h00;
    reg [31:0] phase   = 32'd0;     // bytes consumed since the command byte
    reg [23:0] addr    = 24'd0;
    reg [7:0]  shin    = 8'h00;
    reg [2:0]  ibit    = 3'd0;
    reg [7:0]  oreg    = 8'hFF;
    reg [2:0]  obit    = 3'd7;
    reg        drive   = 1'b0;      // data phase open (set combinationally)
    reg        drive_q = 1'b0;      // ... and registered, which gates MISO
    reg        wel     = 1'b0;      // write enable latch
    reg        cs_seen = 1'b1;      // /CS raised since the last command
    reg        started = 1'b0;      // first output bit already presented

    real t_prev_rise = -1.0;
    real sclk_ns     =  0.0;
    real f_mhz       =  0.0;
    real f_limit     =  0.0;

    initial begin
        // Erased NOR flash is FF, not 00, and that matters here: a blank U9
        // read back as zeroes would look like a valid all-zero image to a
        // loader that only tests for FF. Getting the erased state right is
        // what makes the blank-flash fallback testable at all.
        for (i = 0; i < SIZE_BYTES; i = i + 1) mem[i] = 8'hFF;
        if (MEM_FILE != "") $readmemh(MEM_FILE, mem);
    end

    assign miso = (!cs_n && drive_q) ? oreg[obit] : 1'bz;

    // ---- /CS ---------------------------------------------------------------
    always @(posedge cs_n) begin
        drive       <= 1'b0;
        drive_q     <= 1'b0;
        ibit        <= 3'd0;
        phase       <= 32'd0;
        cmd         <= 8'h00;
        cs_seen     <= 1'b1;
        started     <= 1'b0;
        t_prev_rise <= -1.0;
    end

    always @(negedge cs_n) begin
        ibit    <= 3'd0;
        phase   <= 32'd0;
        drive   <= 1'b0;
        drive_q <= 1'b0;
        started <= 1'b0;
    end

    // ---- bit clock ---------------------------------------------------------
    always @(posedge sclk) if (!cs_n) begin
        sclk_ns     = (t_prev_rise < 0.0) ? 0.0 : ($realtime - t_prev_rise);
        t_prev_rise = $realtime;
        check_rate;

        // ---- input: MSB first, sampled at the start of each high phase ----
        shin = {shin[6:0], mosi};
        if (ibit == 3'd7) begin
            byte_received(shin);          // shin now holds the whole byte
            ibit <= 3'd0;
        end else begin
            ibit <= ibit + 3'd1;
        end

        // ---- output: see the bit-timing note in the header -----------------
        // `started` is not decoration. obit is loaded to 7 when the data phase
        // opens, and the reload trigger is obit reaching 0 -- but the FIRST
        // posedge after the load must present bit 7, not advance past it. The
        // initial state and the reload trigger cannot be the same value, or
        // byte 0 is overwritten by byte 1 before a single bit of it is
        // clocked out and the whole stream arrives shifted by one byte. That
        // failure looks like a bit-order bug and passes a JEDEC ID test by
        // coincidence, because the discarded command-phase byte absorbs the
        // shift.
        if (drive_q) begin
            if (!started) begin
                started <= 1'b1;          // present oreg[7] this phase
            end else if (obit == 3'd0) begin
                obit <= 3'd7;
                oreg <= next_out();
            end else begin
                obit <= obit - 3'd1;
            end
        end else if (drive) begin
            oreg    <= next_out();        // first data byte
            obit    <= 3'd7;
            started <= 1'b0;
        end
        drive_q <= drive;
    end

    // ---- rate check --------------------------------------------------------
    task check_rate;
        begin
            if (sclk_ns > 0.0) begin
                f_mhz   = 1000.0 / sclk_ns;
                f_limit = (cmd == CMD_READ) ? F_MAX_SLOW_MHZ : F_MAX_FAST_MHZ;
                if (f_mhz > f_limit * 1.001) begin      // 0.1% for float slop
                    $display("  FAIL  SCLK %0.3f MHz exceeds the %0.0f MHz limit for command %02h, t=%0t",
                             f_mhz, f_limit, cmd, $time);
                    if (cmd == CMD_READ) begin
                        $display("        03h Read Data is the SLOW command. Use 0Bh Fast Read:");
                        $display("        one extra dummy byte, rated to %0.0f MHz.", F_MAX_FAST_MHZ);
                    end
                    errors = errors + 1;
                end
            end
        end
    endtask

    // ---- command decode ----------------------------------------------------
    task byte_received(input [7:0] b);
        begin
            if (phase == 32'd0) begin
                cmd  = b;
                cmds = cmds + 1;
                if (!cs_seen) begin
                    $display("  FAIL  command %02h issued without /CS being raised first, t=%0t",
                             b, $time);
                    errors = errors + 1;
                end
                cs_seen = 1'b0;
                case (b)
                    CMD_WREN: wel = 1'b1;
                    CMD_WRDI: wel = 1'b0;
                    CMD_CE_C7, CMD_CE_60: begin
                        if (!wel) begin
                            $display("  FAIL  chip erase without WREN, t=%0t", $time);
                            errors = errors + 1;
                        end else begin
                            for (i = 0; i < SIZE_BYTES; i = i + 1) mem[i] = 8'hFF;
                            wel = 1'b0;
                        end
                    end
                    default: ;
                endcase
                if (b == CMD_RDSR1 || b == CMD_JEDEC) drive = 1'b1;
            end
            else if (cmd == CMD_READ || cmd == CMD_FASTREAD || cmd == CMD_PP ||
                     cmd == CMD_SE4K || cmd == CMD_BE64K) begin
                if      (phase == 32'd1) addr[23:16] = b;
                else if (phase == 32'd2) addr[15:8]  = b;
                else if (phase == 32'd3) begin
                    addr[7:0] = b;
                    if (cmd == CMD_READ)  drive = 1'b1;   // data starts at once
                    if (cmd == CMD_SE4K)  do_erase(24'h001000);
                    if (cmd == CMD_BE64K) do_erase(24'h010000);
                end
                else if (cmd == CMD_FASTREAD && phase == 32'd4) begin
                    drive = 1'b1;                          // after the dummy byte
                end
                else if (cmd == CMD_PP) begin
                    do_program(b);
                end
            end
            phase = phase + 32'd1;
        end
    endtask

    task do_erase(input [23:0] span);
        reg [23:0] base;
        begin
            if (!wel) begin
                $display("  FAIL  erase without WREN, t=%0t", $time);
                errors = errors + 1;
            end else begin
                base = addr & ~(span - 24'd1);
                for (i = 0; i < span; i = i + 1)
                    if ((base + i) < SIZE_BYTES) mem[base + i] = 8'hFF;
                wel = 1'b0;
            end
        end
    endtask

    task do_program(input [7:0] b);
        reg [23:0] a;
        begin
            if (!wel) begin
                $display("  FAIL  page program without WREN, t=%0t", $time);
                errors = errors + 1;
            end else begin
                // A page program wraps WITHIN its 256-byte page rather than
                // running on into the next one. Software that relies on
                // crossing the boundary is broken on silicon, so this wraps
                // exactly like the part and lets that bug show here.
                a = {addr[23:8], 8'h00} | ((addr[7:0] + (phase - 32'd4)) & 8'hFF);
                if (a < SIZE_BYTES) mem[a] = mem[a] & b;  // NOR: 1 -> 0 only
            end
        end
    endtask

    // ---- read data source --------------------------------------------------
    function [7:0] next_out;
        reg [7:0] v;
        begin
            case (cmd)
                CMD_RDSR1: v = 8'h00;                     // never busy, see header
                CMD_JEDEC: case (phase - 32'd1)
                               32'd0:   v = 8'hEF;        // Winbond
                               32'd1:   v = 8'h40;        // JV memory type
                               32'd2:   v = 8'h15;        // 2^21 bytes
                               default: v = 8'h00;
                           endcase
                CMD_READ, CMD_FASTREAD: begin
                    v    = mem[addr];
                    addr = addr + 24'd1;                  // the part auto-increments
                    if (addr == 24'd0) begin
                        $display("  FAIL  read wrapped past the end of the array, t=%0t", $time);
                        errors = errors + 1;
                    end
                end
                default: v = 8'hFF;
            endcase
            if (VERBOSE) $display("    [w25q] cmd %02h -> %02h", cmd, v);
            next_out = v;
        end
    endfunction

    task report;
        begin
            $display("  w25q16_model: %0d command(s), %0d error(s)", cmds, errors);
        end
    endtask

endmodule
