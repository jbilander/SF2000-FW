`timescale 1ns / 1ps
`default_nettype none
//
// sdram_ctrl.v — SDR SDRAM controller, OPEN-ROW optimised.
//
// Ported to the SF2000 rev 3A (MAX 10 10M04SCU324) from base64_gateware, where
// it ran on an ECP5 against an IS42S16160B. The SF2000 part is U11, an
// AS4C16M16SA-6 (256 Mbit, 4M x 16 x 4 banks) with the footprint also routed
// for the 128 Mbit AS4C8M16SA -- see ROW_BITS below.
//
// Timing params verified against the Alliance Memory AS4C16M16SA -6 AC table
// (tRCD 18, tRP 18, tRFC 60, tRAS min 42 ns, tCK at CL2 10 ns) at both
// 85.130 MHz (PAL, 11.747 ns) and 85.910 MHz (NTSC, 11.640 ns). Every default
// below clears its minimum at both rates; T_RFC=6 sits exactly on the
// 60 ns minimum, so do not reduce it. CAS_LAT=2 is legal because tCK at CL2
// is 10 ns and the slowest grid period here is 11.64 ns.
//
// Drop-in replacement for the simple controller: IDENTICAL req/ack interface,
// so fastmem_zii and base64_top are unchanged. The difference is internal:
// instead of a full activate -> R/W-with-auto-precharge on every access, this
// version keeps the active row OPEN in each bank and skips the activate on a
// same-row hit. Only when the requested row differs from the open row in that
// bank do we precharge the old row and activate the new one.
//
// Why this matters: spatially-local access (code loops, sequential data — e.g.
// a Dhrystone loop) mostly hits the already-open row, dropping an access from
// ~8-10 clocks (activate+CAS+precharge) to ~3-4 (just CAS+data). At 7 MHz that
// clears the 68000's S4 DTACK-sample point with margin -> no wait state. At
// turbo (42 MHz) it's the difference between the SDRAM keeping up or not.
//
// Correctness notes:
//  * We never use auto-precharge (A10=0 on R/W commands) so rows stay open.
//  * Refresh requires all banks precharged first: before an auto-refresh we
//    precharge-all and mark every bank closed, then refresh.
//  * tRAS (activate-to-precharge min) and tRC are respected via the row being
//    open across multiple accesses; a lone activate+immediate-precharge path
//    (row change) waits tRCD then the access then tRP.
//  * Read/write to an open row: issue the command, honour CAS latency, done.
//
// TIMING params in clk cycles (defaults for ~85 MHz, conservative for a -7
// grade part and verified above for the -6). Same as the simple controller
// plus tRAS.
//
// ---------------------------------------------------------------------------
// 24x / CL3 PORT (IS42S16800J-5), 2026-12-26.
//
// Defaults below are now for the SDRAM at 24 x C7M = 171.818 MHz (NTSC), CL3,
// against an IS42S16800J-5BL/-5BLI: 128 Mbit, 2M x16 x4, tCK3 min 5.0 ns
// (200 MHz), tAC3 max 4.8 ns, tRCD 15, tRP 15, tRAS 38, tRC 55 ns, 4096 rows
// per 64 ms. Every row timing is LOOSER in cycles than the Alliance -6 needed
// at 12x even though the period halved, because the ISSI -5 improves every one
// of them in nanoseconds.
//
// Why 24x: it is the only grid-preserving multiple above 2x that reaches zero
// wait states on a 68000 row-hit read. The SDRAM clock must be an integer
// multiple of both C7M and the CPU clock, so the set is 2x (85.9 MHz, one wait),
// 3x (128.9, still one wait) and 4x (171.8, zero). The gain comes mostly from
// the capture quantisation halving from 11.640 to 5.820 ns, not from the read
// itself.
//
// To revert to 12x / CL2 against the Alliance -6, pass:
//   CLK_HZ 85_130_000, T_RCD 2, T_RP 2, T_RAS 5, T_RFC 6, CAS_LAT 2, T_REFI 640
// The testbenches do exactly that, so the 8-config regression still covers it.
//
// THREE THINGS CHANGED BEYOND THE PARAMETERS, and all three are silent failures
// if you only retune the numbers:
//
//   1. rdata is no longer captured on negedge clk. See the capture comment.
//   2. INITW was 14, which holds 16383; INIT_CYCLES at 171.8 MHz is 17100, so
//      the 100 us power-up wait truncated to ~43 us and violated the
//      datasheet's initialisation sequence.
//   3. refresh_timer was 11 bits, holding 2047; T_REFI for 4096 rows at
//      171.8 MHz is 2684, so it wrapped and over-refreshed by 30%.
// ---------------------------------------------------------------------------
module sdram_ctrl #(
    parameter integer CLK_HZ      = 171_818_182,
    parameter integer T_RCD       = 3,    // activate -> r/w        (>=15 ns)
    parameter integer T_RP        = 3,    // precharge              (>=15 ns)
    parameter integer T_RAS       = 7,    // activate -> precharge  (>=38 ns)
    parameter integer T_RFC       = 10,   // refresh / tRC          (>=55 ns)
    parameter integer CAS_LAT     = 3,
    // EXTRA clk_sys cycles between issuing READ and rdata being valid, ON TOP
    // of CAS_LAT. Zero at 12x; TWO at 24x, and getting this wrong is silent
    // corruption rather than a build error.
    //
    // Why it is not zero at 24x. The FSM's wait has to cover the whole round
    // trip, and at 5.820 ns the board delays no longer disappear inside one
    // period. From the Fitter, measured, not estimated:
    //
    //   clk[2] launch edge -> CLK_SDRAM at the pin        5.156 ns
    //   +1.455 (clk[0] at 450 deg) -> SDRAM sees its edge 6.611
    //   + CL3                                            24.071
    //   + tAC                                            30.071  (at the pad)
    //   + pad -> capture register                        31.779
    //                                                   = 5.46 periods
    //
    // The FSM registers ack 4 cycles after issuing READ when this is 0, so it
    // would ack TWO CYCLES BEFORE THE DATA LANDS and hand over whatever the
    // capture register last held. The 24x testbench did not catch it because
    // it drives the SDRAM clock with zero output delay -- the clock reaching
    // the pin 5.156 ns late is exactly what the simulation cannot see.
    parameter integer RD_PIPE     = 2,
    parameter integer T_MRD       = 2,    // >=10 ns, 2 cycles either way
    // 4096 rows / 64 ms = 15.625 us. That is 2684 cycles at NTSC and 2660 at
    // PAL, and PAL is the binding one because its period is LONGER: the same
    // count there spans more time. 2660 clears the window at both standards
    // (15.624 us PAL, 15.481 us NTSC), which is the same way 640 covered both
    // at 12x. For the 256 Mbit part (8192 rows) halve it to 1330.
    parameter integer T_REFI      = 2660,
    parameter integer T_INIT_US   = 100,
    // Density select. 13 = 256 Mbit AS4C16M16SA (4M x16 x4, rows A0-A12).
    //                 12 = 128 Mbit AS4C8M16SA  (2M x16 x4, rows A0-A11).
    // The rev 3A footprint routes all 13 address lines; on the 128 Mbit part
    // ball G1 (A12) is a no-connect, and this controller then drives it low
    // during ACTIVATE, which that part ignores. Column is A0-A8 and A10 is
    // held low on every READ/WRITE, so no auto-precharge, at either density.
    // The IS42S16800J-5 is the 128 Mbit organisation: 2M x16 x4 banks, rows
    // A0-A11, columns A0-A8. ROW_BITS now defaults to 12 to match it, and
    // T_REFI above is sized for its 4096 rows. Set 13 and T_REFI 1342 for a
    // 256 Mbit part.
    parameter integer ROW_BITS    = 12
)(
    input  wire        clk,
    // Read-data capture clock. Same frequency as clk, its own PLL phase.
    // See the rdata capture comment below for why this cannot just be clk or
    // ~clk at 171.8 MHz. Tie it to clk for a 12x CL2 build.
    input  wire        clk_cap,
    input  wire        reset,

    // ---- CPU-side request/ack handshake (UNCHANGED) ----
    input  wire        req,
    input  wire        we,
    input  wire        wr_valid,     // 1 = wdata/byte_en are valid (gate WRITE)
    input  wire [23:0] addr,          // word address {row[12:0],bank[1:0],col[8:0]}
    input  wire [15:0] wdata,
    input  wire [1:0]  byte_en,
    output reg         ack,
    // Combinational ack, asserted in the SAME cycle the CAS data lands on dq
    // rather than the cycle after. Worth one master clock, which is exactly
    // what separates one wait state from none at 6x.
    //
    // This is NOT the unsafe "EARLY_ACK" that green-screened the machine.
    // That acked on the MOTHERBOARD's DTACK, before the slave had driven
    // data. Here the data is demonstrably on dq -- we are sampling it on this
    // very edge -- so the value handed over is real.
    output wire        ack_early,
    output wire [15:0] rdata_live,
    output reg  [15:0] rdata,
    output wire        ready,

    // ---- SDRAM pins ----
    output reg  [12:0] sdram_a,
    output reg  [1:0]  sdram_ba,
    inout  wire [15:0] sdram_dq,
    output reg  [1:0]  sdram_dqm,
    output wire        sdram_clk,
    output reg         sdram_cke,
    output reg         sdram_cs_n,
    output reg         sdram_ras_n,
    output reg         sdram_cas_n,
    output reg         sdram_we_n
);

    // ---- address split ----
    // a_row stays 13 bits wide at either density, so open_row[], cur_row and
    // sdram_a are untouched by the ROW_BITS switch; at 12 the top bit is tied
    // low and addr[23] simply is not decoded. The ternary tests a parameter,
    // so it constant-folds away -- no mux, no logic cells.
    wire [8:0]  a_col  = addr[8:0];
    wire [1:0]  a_bank = addr[10:9];
    wire [12:0] a_row  = (ROW_BITS == 13) ? addr[23:11] : {1'b0, addr[22:11]};

    assign sdram_clk = clk;    // real pin driven via ODDR in the top

    // ---- DQ tristate ----
    reg [15:0] dq_out;
    // The power-up initialiser gives MAX 10 its configuration-time state, so
    // the bus is not driven when CONF_DONE rises.
    reg        dq_oe = 1'b0;
    assign sdram_dq = dq_oe ? dq_out : 16'bz;

    // DRIVEN BY ITS OWN UNCONDITIONAL REGISTER, outside the FSM block, for the
    // same reason rdata is: that is the only shape Quartus will pack into the
    // pad's output-enable cell. Keeping it inside the FSM put it under
    // `if (reset) ... else`, which makes !reset an enable (a LOAD) while the
    // default `dq_oe <= 1'b0` takes the sync-clear port -- both at once. The
    // Fitter then refused all sixteen pads:
    //
    //     Warning (176279): Can't pack register node "u_sdram|dq_oe" into I/O
    //     pin "DQ0". The node cannot simultaneously use clear and load signals.
    //
    // which dropped packed output registers to 37 and made dq_oe the binding
    // write path: +0.641 against dq_out[3] at +1.113 (12 mA, Slow 85C).
    //
    // An earlier version of this comment said "no reset on dq_oe" and believed
    // that was enough. It was not -- leaving it OUT of the reset branch does
    // not help while the block itself is reset-guarded, because the guard is
    // what becomes the enable.
    //
    // Behaviour is unchanged: the condition below is exactly the old S_RW write
    // branch, and under reset `state` moves to S_INIT_WAIT, which makes it
    // false on the next edge -- one cycle of exposure, not a held value for as
    // long as reset is applied.
    wire dq_oe_next = (state == S_RW) && (timer == 4'd0) && cur_we && wr_valid;
    always @(posedge clk) dq_oe <= dq_oe_next;

    // dq_out IS UNCONDITIONAL TOO, and for a subtler reason than dq_oe.
    //
    // Writing it only in the S_RW write branch gave the packed output register
    // a CLOCK ENABLE, and the enable term is the state/timer decode. Quartus
    // then factored that decode out as a shared node -- dq_oe_next~0 with
    // FANOUT 37, dq_oe_next~2 with FANOUT 32 -- and reused it for the address
    // bus as well, which spread it across the die and made these the worst
    // paths in the design:
    //     timer[1] -> dq_out[3]    -0.655   (5.705 ns, 4.055 of it routing)
    //     timer[2] -> dq_out[3]    -0.625
    //     timer[0] -> dq_out[3]    -0.449
    //     timer[1] -> dq_out[11]   -0.300
    // Introducing dq_oe_next is what created that shared term; this removes it
    // from the dq_out cone entirely. The path becomes wdata pin -> register.
    //
    // CORRECTNESS: dq_out now tracks wdata every cycle, but the pad is
    // tri-stated except when dq_oe is high, and dq_oe rises on exactly the
    // edge that used to do `dq_out <= wdata` -- both registers see the same
    // cycle's wdata, so the value presented to the SDRAM is bit-identical.
    // The cost is that the register toggles on idle cycles (a little dynamic
    // power) instead of holding.
    always @(posedge clk) dq_out <= wdata;

    // sdram_a IS UNCONDITIONAL, and this is the one that took three rounds to
    // see. Assigned per-state inside the FSM it gave the packed output
    // register a CLOCK ENABLE -- DDIOOUTCELL's `ena` is the register's clock
    // enable, NOT an output tri-state. Every remaining violation in the design
    // ended at sdram_a[*]|ena, from five different sources, because the enable
    // term is the entire command decode:
    //     row_open[3]        -> Equal7~0     -> sdram_a[8]~12/13/14 -> ena
    //     bank_open          -> sdram_a[8]~8/9/14                   -> ena
    //     timer[3]           -> dq_oe_next~0 -> sdram_a[8]~11/14    -> ena
    //     state.S_INIT_MODE  -> WideOr4~0/1  -> sdram_a[8]~13/14    -> ena
    // all converging on sdram_a[8]~14 (fanout 9), then 1.611 ns of routing
    // from X4_Y3 to the pad at X11_Y0. Worst case -0.378 at Slow 85C.
    //
    // THE SDRAM DOES NOT NEED THE ADDRESS TO HOLD. It latches A[] only on a
    // command edge -- /CS low with RAS/CAS/WE decoded. On a NOP cycle the
    // address lines are don't-care. No hold path means no enable: just a
    // function of state, computed combinationally and registered every cycle.
    //
    // The case below reads "the address this state's command needs". It is
    // correct because set_cmd() registers on the same edge from the same
    // pre-edge state, so a command and its address reach the pins together.
    reg [12:0] sdram_a_next;
    always @* begin
        case (state)
            S_INIT_PRE  : sdram_a_next = 13'd1024;            // A10=1, all banks
            S_INIT_MODE : sdram_a_next = MODE_REG;
            S_IDLE      : sdram_a_next = 13'd1024;            // refresh pre-all
            S_DECIDE    : sdram_a_next = hit       ? {4'b0000, cur_col}
                                       : bank_open ? 13'd0    // A10=0, this bank
                                       :             cur_row; // ACTIVATE
            S_PRECHG    : sdram_a_next = cur_row;             // ACTIVATE after tRP
            S_RW        : sdram_a_next = {4'b0000, cur_col};  // READ or WRITE
            default     : sdram_a_next = {4'b0000, cur_col};  // NOP: don't-care
        endcase
    end
    always @(posedge clk) sdram_a <= sdram_a_next;

    // ---- read data capture ----
    // UNCONDITIONAL on purpose: no enable, no reset. That is the only shape
    // Quartus will pack into the pad's own input register, and the pad register
    // is the difference between a read closing and missing by three
    // nanoseconds. Written as "rdata <= sdram_dq" inside the FSM it picks up an
    // enable, which puts a mux between the pin and the flop and makes packing
    // impossible -- the Fitter names that mux rdata~N|combout, and it costs
    // 1.849 ns of routing on the DQ3 path alone.
    //
    // It is free in latency. ack is registered in S_RD_DONE, so the requester
    // sees it one cycle later, and by then this register holds the value
    // sampled for that access. The one discipline it imposes is that rdata must
    // be read in the cycle ack is high, because it no longer holds afterwards.
    // Both the BIST and the testbench already do that.
    //
    // A DEDICATED CAPTURE PHASE, and this is the one change at 24x that is not
    // a parameter. It replaces `always @(negedge clk)`, which was right at 12x
    // and is actively wrong here.
    //
    // At 12x the falling edge sat half a period (5.820 ns) after the launch
    // edge, past tAC and in the middle of the eye; measured slack went from
    // -2.537 to about +3.4. At 24x half a period is 2.910 ns and tAC3 is
    // 4.8 ns, so AT THE FALLING EDGE THE DATA HAS NOT ARRIVED YET. The negedge
    // trick does not degrade here, it inverts.
    //
    // Nor can the rising edge of clk do it, and not for want of a phase. The
    // two constraints pull apart once the period halves:
    //
    //   writes  the SDRAM must sample command/address/data, so its clock edge
    //           has to fall at least t_co + tCMS (~6.5 ns) after the clk_sys
    //           edge that launched them, and before the data changes again
    //           -- roughly 7.25 to 10.77 ns, centred near 9.0.
    //   reads   the capture edge has to sit inside tAC3..tOH of the SDRAM's
    //           launch edge, an eye 3.52 ns wide.
    //
    // At 11.640 ns one phase satisfies both, which is what the 218.57 deg
    // balance point does in the 12x build. At 5.820 ns the write-optimal phase
    // puts the capture edge about 3.9 ns off the eye centre and the eye is only
    // +/-1.76, so there is no single phase. Hence a fourth PLL output whose
    // phase is chosen for reads alone, independently of the SDRAM clock pin.
    //
    // Still unconditional and still a single clock, which is what keeps it
    // packed in the pad's own input register -- see the paragraph above; an
    // enable here puts a mux between pin and flop and costs 1.849 ns on DQ3.
    //
    // Phase is 37 VCO taps (3845 ps, 237.86 deg at 171.8 MHz), computed from
    // the FITTER'S MEASURED DELAYS: clock-to-pin 5.156, tAC, pad-to-register
    // 1.708. Those put the data valid window at 31.779..34.099 ns after the
    // clk_sys launch edge and 37 taps lands a capture edge on its centre.
    //
    // It was 21 taps (135 deg) first, from estimates that assumed the clock
    // reached the SDRAM instantly. It does not -- it takes 5.156 ns -- and
    // that put the nearest edge 1.656 ns off centre against an eye only
    // +/-1.16 ns wide. OUTSIDE THE EYE: it would have captured garbage on
    // silicon while simulating perfectly. pll171.v's header has the working.
    //
    // Tie clk_cap to ~clk for a 12x CL2 build: that reproduces the old
    // `always @(negedge clk)` exactly, which is what the regression does.
    always @(posedge clk_cap) rdata <= sdram_dq;

    // ---- commands {cs,ras,cas,we} ----
    assign ack_early  = (state == S_RD_DONE) || (state == S_WR_DONE);
    assign rdata_live = sdram_dq;

    localparam CMD_NOP      = 4'b0111;
    localparam CMD_ACTIVE   = 4'b0011;
    localparam CMD_READ     = 4'b0101;
    localparam CMD_WRITE    = 4'b0100;
    localparam CMD_PRECHG   = 4'b0010;
    localparam CMD_REFRESH  = 4'b0001;
    localparam CMD_LOADMODE = 4'b0000;
    localparam CMD_NOP_DES  = 4'b1111;

    task set_cmd(input [3:0] c);
        begin
            sdram_cs_n  <= c[3];
            sdram_ras_n <= c[2];
            sdram_cas_n <= c[1];
            sdram_we_n  <= c[0];
        end
    endtask

    localparam [2:0]  CL3 = CAS_LAT[2:0];
    localparam [12:0] MODE_REG = {3'b000, 1'b0, 2'b00, CL3, 1'b0, 3'b000};

    localparam integer INIT_CYCLES = (CLK_HZ/1_000_000)*T_INIT_US;
    // WAS a hard 14, which holds 16383. At 171.818 MHz INIT_CYCLES is
    // 171 * 100 = 17100, so init_cnt wrapped and the mandatory 100 us power-up
    // wait silently became ~43 us -- the device would have been initialised out
    // of spec, which is the sort of fault that shows up as one machine in ten
    // not booting rather than as a build error. Derived now so it cannot
    // happen again at any clock.
    localparam integer INITW = $clog2(INIT_CYCLES + 1);
    reg [INITW-1:0] init_cnt;

    // WAS [10:0], which holds 2047. T_REFI for the ISSI J's 4096 rows at
    // 171.818 MHz is 2684: it wrapped at 2048 and refreshed 31% too often.
    // Harmless for retention, but it stole bus cycles and would have quietly
    // flattered nothing while costing throughput. Widened and derived.
    localparam integer REFW = $clog2(T_REFI + 1);
    reg [REFW-1:0] refresh_timer;
    reg            refresh_due;

    // ---- open-row tracking: one open row + valid flag per bank ----
    // Refresh deferral: bounded so refresh can never actually be starved.
    localparam [7:0] REF_DEFER = 8'd64;
    reg  [7:0] ref_defer = 8'd0;
    wire       ref_urgent = (ref_defer >= REF_DEFER);

    // ---- REGISTERED REFRESH-GO: why `req` is not allowed near a command ----
    //
    // THE PROBLEM THIS SOLVES. With MapROM wired in, ten paths violated setup
    // at the Slow 100C corner, every one of them ending at sdram_we_n or
    // sdram_cas_n, and every one of them starting at a register in fastmem_zii
    // (owns_r -0.599, mr_win_r -0.563, dma_space_r -0.410, bstate.B_REQ
    // -0.322, bstate.B_IDLE -0.120) or at sdram_bist|req (-0.108). The worst
    // was 5 logic levels and 5.667 ns of data delay against a 5.820 ns period,
    // of which 3.790 ns -- 67% -- was interconnect, including ONE hop of
    // 1.726 ns from LCCOMB_X9_Y7 to LCCOMB_X1_Y2.
    //
    // That hop is not congestion: the router reported 3% average interconnect
    // usage. It is geometry. fastmem's registers sit at X14_Y7, pulled there
    // by the 68000 address and data pins; sdram_we_n is pinned at X0_Y2
    // because that is where the SDRAM's WE pin is. Fourteen columns apart,
    // with five LUTs strung along the crossing and no flop anywhere in it.
    //
    // WHY `req` WAS ON THAT PATH AT ALL, WHICH IS THE WHOLE POINT. `req`
    // appears in exactly three places in this module:
    //
    //   * S_IDLE's launch branch -- issues NO command. It latches cur_bank,
    //     cur_row, cur_col, cur_we, hit, bank_open and ras_ok and moves to
    //     S_DECIDE, which is where the command is actually produced, from
    //     registers. That is the pipelined dispatch S_DECIDE documents.
    //   * S_ACK_WAIT -- drives `state` only.
    //   * The refresh condition below, which DOES call set_cmd(CMD_PRECHG)
    //     and set_cmd(CMD_REFRESH).
    //
    // So `req` never reached a command output through a CPU access. It reached
    // it only through the refresh decision -- and CMD_REFRESH is 4'b0001, so
    // that single branch is also where the sdram_cas_n group came from.
    //
    // Registering the decision therefore breaks the die crossing with a flop,
    // exactly as an input pipeline stage on `req` would, EXCEPT that the extra
    // clock lands on refresh instead of on the access. Access latency is
    // untouched, because the launch branch was never producing a command.
    // The chain owns_r -> fm_space -> b_req now ends at ref_go's D input,
    // which the fitter may place beside fastmem, and ref_go -> command decode
    // -> pad stays inside sdram_ctrl beside the pins.
    //
    // WHY THE DEFERRAL IS FREE. ref_defer already tolerates REF_DEFER = 64
    // clocks of deferral against one refresh per T_REFI = 2660, and the
    // retention window is 64 ms. One more clock is 5.82 ns on a 15.5 us
    // interval: 0.04%.
    //
    // WHAT IT COSTS, STATED HONESTLY. The condition now sees a one-clock-stale
    // `req`. If a refresh falls due in precisely the clock a request arrives,
    // the old code deferred the refresh and this starts it, so that access
    // eats precharge + tRFC -- the 22-CPU-clock outlier the comment in S_IDLE
    // describes. The difference is scope: that used to happen whenever a
    // refresh fell due mid-cycle, and now only when the two coincide in one
    // clock out of 2660.
    //
    // MEASURED, tb_dtack -GDTACK_SRC=2, 406 accesses including the 400-access
    // refresh-collision sweep:
    //
    //              before        after
    //   wait states   694          694
    //   worst case      5            5
    //   average     1.709        1.709
    //   per case    w hit 1, r hit 2, r miss 3, w miss 4  -- all unchanged
    //
    // Byte-identical. MUTATION CHECK, because an identical result can also
    // mean the change did nothing: forcing `ref_go <= 1'b0` (refresh never
    // fires) gives 682 / 4 / 1.680, so the bench is sensitive to refresh
    // activity and this flop is really in the netlist.
    //
    // WHAT THAT MEASUREMENT DOES NOT PROVE. 163 us of simulation is about 10
    // refresh intervals, and the collision window is one clock in 2660, so
    // the bench almost certainly never hit the stale-req case. The claim it
    // supports is that the COMMON path is unchanged. The rare case is bounded
    // by argument, not by measurement: its penalty is precharge + tRFC, which
    // is exactly what the pre-deferral code paid on EVERY refresh, and it can
    // occur at most once per refresh interval.
    reg ref_go = 1'b0;
    reg [12:0] open_row [0:3];
    reg [3:0]  row_open;          // bit b = bank b has an open row
    reg [3:0]  ras_timer [0:3];   // per-bank tRAS since activate (saturating)

    // ---- FSM ----
    localparam S_INIT_WAIT = 4'd0,
               S_INIT_PRE  = 4'd1,
               S_INIT_REF1 = 4'd2,
               S_INIT_REF2 = 4'd3,
               S_INIT_MODE = 4'd4,
               S_IDLE      = 4'd5,
               S_PRECHG    = 4'd6,   // close wrong row before activating
               S_ACTIVE    = 4'd7,   // activate target row
               S_RW        = 4'd8,   // issue read/write to open row
               S_RD_WAIT   = 4'd9,
               S_RD_DONE   = 4'd10,
               S_WR_DONE   = 4'd11,
               S_REF_PRE   = 4'd12,  // precharge-all before refresh
               S_REFRESH   = 4'd13,
               S_ACK_WAIT  = 4'd14,  // hold after ack until req deasserts
               S_DECIDE    = 4'd15;  // act on the registered row-hit decision

    reg [3:0]  state;
    reg [3:0]  timer;
    // Registered row-hit decision. S_IDLE used to mux open_row[a_bank],
    // compare 13 bits against a_row, decode the command AND select the address
    // source all between two edges -- nine LUT levels, 8.78 ns against a
    // 5.820 ns period (-3.762 at 24x). These two bits cut it in half: S_IDLE
    // ends at them, S_DECIDE starts from them. They are written in the SAME
    // cycle the address is latched, from the same live address, so there is no
    // staleness -- the cost is one clk_sys cycle, which is the OPT B saving
    // handed back.
    //
    // WHAT THAT CYCLE COSTS, measured, not assumed:
    //   24x (the build):  average wait states 0.709 -> 0.712, worst 5 -> 6.
    //                     Row hit still 1, row miss still 2. Flat across a
    //                     t_co sweep of 2.0 to 14.0 ns, 0 timing violations.
    //                     One clk_sys is 5.820 ns and the 68000 samples DTACK
    //                     every 11.640, so the extra cycle lands inside the
    //                     existing slack on almost every access.
    //   12x (the fallback): row hit goes from 1 wait state to 2. Real cost.
    //                     12x is already the slow path and is not the target;
    //                     if it ever becomes the target again, revisit this.
    // Do not "optimise" S_DECIDE back into S_IDLE: that is what produced the
    // nine-level 8.78 ns path and -3.762 ns of slack at 24x.
    reg        hit       = 1'b0;
    reg        bank_open = 1'b0;
    // Same treatment for the tRAS check. The first S_DECIDE build left this
    // one in: ras_timer[cur_bank] (a 4:1 mux) >= T_RAS (a compare) still fed
    // the command decode and the address mux in one cycle --
    //   cur_bank[0] -> Mux14~0 -> Mux14~1 -> LessThan3~0 -> Selector34~8
    //               -> sdram_a[1]~7 -> sdram_a[1]~9 -> sdram_a[5]|ena
    // seven levels, 7.130 ns, -2.113. Registering it removes the first three.
    //
    // SAFE BY CONSTRUCTION: ras_timer only counts UP, so a value registered
    // one cycle ago can only UNDERSTATE how much tRAS has elapsed. The error
    // direction is always "wait longer", never "precharge too early".
    //
    // It is written in exactly the two places where the bank it refers to is
    // unambiguous: in S_IDLE from a_bank, on the same edge that latches
    // cur_bank <= a_bank (so the first S_DECIDE cycle sees a value for the
    // RIGHT bank), and in S_DECIDE's wait branch from cur_bank (so looping
    // while tRAS is unmet still makes progress instead of deadlocking).
    reg        ras_ok    = 1'b0;
    reg        init_done;
    reg [1:0]  cur_bank;
    reg [12:0] cur_row;
    reg [8:0]  cur_col;
    reg        cur_we;

    assign ready = init_done;

    integer b;

    always @(posedge clk) begin
        if (reset) begin
            state       <= S_INIT_WAIT;
            init_cnt    <= INIT_CYCLES[INITW-1:0];
            sdram_cke   <= 1'b0;
            set_cmd(CMD_NOP_DES);
            // sdram_ba, dq_oe and rdata are deliberately NOT reset here.
            // sdram_ba is a don't-care while /CS is high, which it is for the
            // whole of reset, and resetting it blocks pad packing for the same
            // clear-and-load reason as dq_oe. rdata is now the unconditional
            // pad capture register above and has no reset by construction.
            sdram_dqm   <= 2'b11;
            ack         <= 1'b0;
            timer       <= 4'd0;
            refresh_timer <= {REFW{1'b0}};
            refresh_due <= 1'b0;
            ref_go      <= 1'b0;
            init_done   <= 1'b0;
            row_open    <= 4'b0000;
            for (b=0;b<4;b=b+1) begin open_row[b] <= 13'd0; ras_timer[b] <= 4'd0; end
        end else begin
            ack   <= 1'b0;
            set_cmd(CMD_NOP);

            // refresh interval timer
            if (init_done) begin
                if (refresh_timer >= T_REFI[REFW-1:0]) begin
                    refresh_timer <= {REFW{1'b0}};
                    refresh_due   <= 1'b1;
                end else
                    refresh_timer <= refresh_timer + {{(REFW-1){1'b0}}, 1'b1};
            end

            // saturating per-bank tRAS counters
            // NOTE the begin/end. The original for-loop body was a single
            // statement with no begin/end; inserting the ref_defer lines
            // above it silently pushed the tRAS counter OUT of the loop,
            // where b holds its terminal value 4 -- out of range for both
            // row_open[3:0] and ras_timer[0:3]. ras_timer then never
            // incremented, so "ras_timer[a_bank] >= T_RAS" was never true and
            // every row miss on an already-open bank stalled in S_IDLE until
            // the next refresh cleared row_open. That is the 2992 -> 1354
            // regression: not timing, a missing begin/end.
            for (b=0;b<4;b=b+1) begin
                if (row_open[b] && ras_timer[b] != 4'hF)
                    ras_timer[b] <= ras_timer[b] + 4'd1;
            end
            if (refresh_due && ref_defer < 8'hFF) ref_defer <= ref_defer + 8'd1;
            if (!refresh_due)                     ref_defer <= 8'd0;

            // The refresh decision, one clock early. See the declaration for
            // why this flop exists. It is overridden inside S_IDLE's refresh
            // branch so it cannot fire twice -- a later nonblocking assignment
            // in the same block wins, which is how refresh_due is handled too.
            ref_go <= refresh_due && (!req || ref_urgent);

            case (state)
            // ---------------- INIT ----------------
            S_INIT_WAIT: begin
                sdram_cke <= 1'b1;
                sdram_dqm <= 2'b11;
                if (init_cnt == 0) state <= S_INIT_PRE;
                else               init_cnt <= init_cnt - 1'b1;
            end
            S_INIT_PRE: begin
                set_cmd(CMD_PRECHG);
                timer <= T_RP[3:0];
                state <= S_INIT_REF1;
            end
            S_INIT_REF1: begin
                if (timer != 0) timer <= timer - 1'b1;
                else begin
                    set_cmd(CMD_REFRESH);
                    timer <= T_RFC[3:0];
                    state <= S_INIT_REF2;
                end
            end
            S_INIT_REF2: begin
                if (timer != 0) timer <= timer - 1'b1;
                else begin
                    set_cmd(CMD_REFRESH);
                    timer <= T_RFC[3:0];
                    state <= S_INIT_MODE;
                end
            end
            S_INIT_MODE: begin
                if (timer != 0) timer <= timer - 1'b1;
                else begin
                    set_cmd(CMD_LOADMODE);
                    sdram_ba <= 2'b00;
                    timer    <= T_MRD[3:0];
                    state    <= S_IDLE;
                    init_done <= 1'b1;
                end
            end
            // ---------------- IDLE / dispatch ----------------
            S_IDLE: begin
                sdram_dqm <= 2'b11;
                if (timer != 0) begin
                    timer <= timer - 1'b1;
                end else if (ref_go) begin
                    // A pending CPU access now takes priority over refresh.
                    // Previously refresh_due was tested BEFORE req, so a
                    // refresh falling due while the 68000 was mid-cycle
                    // inserted precharge-all + tRFC + a guaranteed row miss
                    // into that cycle -- the source of the 22-CPU-clock
                    // outliers. Refresh has enormous slack (one per 640
                    // clocks against a 64 ms window), so deferring it by up
                    // to REF_DEFER clocks costs nothing and is bounded.
                    //
                    // THE CONDITION IS NOW A REGISTER, not `refresh_due &&
                    // (!req || ref_urgent)` read live. That is what keeps
                    // `req` -- and therefore every fastmem_zii register behind
                    // it -- out of this branch's set_cmd calls and off the
                    // path to sdram_we_n and sdram_cas_n. The declaration of
                    // ref_go has the full reasoning and the slack figures.
                    //
                    // Clearing ref_go here is what stops a second refresh:
                    // refresh_due is still high while this branch evaluates,
                    // so the blanket `ref_go <= refresh_due && ...` above
                    // would re-arm it for one more clock. State has already
                    // moved to S_REF_PRE/S_REFRESH by then and tRFC is 10
                    // clocks, so it could not actually fire -- but relying on
                    // another state's timer for correctness here would be a
                    // trap for whoever edits S_REFRESH next.
                    ref_go      <= 1'b0;
                    refresh_due <= 1'b0;
                    ref_defer   <= 8'd0;
                    // must close all rows before refresh
                    if (row_open != 4'b0000) begin
                        // NOTE: restoring the evicted row after refresh was
                        // tried and measured a wash (w2 556->561 but w3/w4
                        // 514->511), so it is deliberately NOT done. The
                        // post-refresh miss is cheaper than the extra
                        // ACTIVATE plus tRCD it would cost.
                        set_cmd(CMD_PRECHG);
                        row_open <= 4'b0000;
                        timer <= T_RP[3:0];
                        state <= S_REF_PRE;
                    end else begin
                        set_cmd(CMD_REFRESH);
                        timer <= T_RFC[3:0];
                        state <= S_REFRESH;
                    end
                end else if (req) begin
                    // latch the request. Only the ADDRESS and direction are
                    // captured here. Write DATA is NOT latched - it is sampled
                    // live at the WRITE command, which is gated on wr_valid.
                    // This lets a write request start early (address valid at
                    // AS) before the 68000 has driven the data (DS asserts a
                    // period later on writes). cur_we is the single source of
                    // truth for read vs write in S_RW.
                    cur_bank  <= a_bank;
                    cur_row   <= a_row;
                    cur_col   <= a_col;
                    cur_we    <= we;
                    // Open-row decision, REGISTERED. The mux and the 13-bit
                    // compare end here; the dispatch that used to follow them
                    // in this same cycle now happens in S_DECIDE. Evaluated
                    // from the live address on the same edge that latches it.
                    hit       <= row_open[a_bank] && (open_row[a_bank] == a_row);
                    bank_open <= row_open[a_bank];
                    ras_ok    <= (ras_timer[a_bank] >= T_RAS[3:0]);
                    state     <= S_DECIDE;
                end
            end
            // Dispatch from the registered decision. Every source read here is
            // a register, so the path to the address pads is decode + mux, not
            // mux + compare + decode + mux.
            S_DECIDE: begin
                if (hit) begin
                    // row already open: issue the READ now. Writes still route
                    // via S_RW because the WRITE command waits for wr_valid.
                    timer <= 4'd0;
                    if (!cur_we) begin
                        sdram_ba  <= cur_bank;
                        set_cmd(CMD_READ);
                        sdram_dqm <= 2'b00;
                        timer     <= CAS_LAT[3:0] + RD_PIPE[3:0];
                        state     <= S_RD_WAIT;
                    end else begin
                        state <= S_RW;
                    end
                end else if (bank_open) begin
                    // wrong row open: precharge it (respect tRAS), then activate
                    ras_ok <= (ras_timer[cur_bank] >= T_RAS[3:0]);
                    if (ras_ok) begin
                        set_cmd(CMD_PRECHG);
                        sdram_ba <= cur_bank;
                        row_open[cur_bank] <= 1'b0;
                        timer <= T_RP[3:0];
                        state <= S_PRECHG;
                    end
                    // else tRAS not met: stay here and retry next cycle. hit
                    // and bank_open are registered and nothing in this state
                    // changes them, so re-evaluating is safe.
                end else begin
                    // bank closed: activate directly
                    set_cmd(CMD_ACTIVE);
                    sdram_ba <= cur_bank;
                    open_row[cur_bank] <= cur_row;
                    row_open[cur_bank] <= 1'b1;
                    ras_timer[cur_bank] <= 4'd0;
                    timer <= T_RCD[3:0];
                    state <= S_ACTIVE;
                end
            end
            // wait tRP after precharging the wrong row, then activate target
            S_PRECHG: begin
                if (timer != 0) timer <= timer - 1'b1;
                else begin
                    set_cmd(CMD_ACTIVE);
                    sdram_ba <= cur_bank;
                    open_row[cur_bank] <= cur_row;
                    row_open[cur_bank] <= 1'b1;
                    ras_timer[cur_bank] <= 4'd0;
                    timer <= T_RCD[3:0];
                    state <= S_ACTIVE;
                end
            end
            // wait tRCD after activate, then issue R/W
            S_ACTIVE: begin
                if (timer != 0) timer <= timer - 1'b1;
                else state <= S_RW;
            end
            // issue read or write to the (now open) row
            S_RW: begin
                if (timer != 0) begin
                    timer <= timer - 1'b1;      // finishing tRCD after activate
                end else if (!cur_we) begin
                    // READ: issue immediately (row is open/active)
                    sdram_ba <= cur_bank;
                    set_cmd(CMD_READ);
                    sdram_dqm <= 2'b00;
                    timer <= CAS_LAT[3:0] + RD_PIPE[3:0];
                    state <= S_RD_WAIT;
                end else if (wr_valid) begin
                    // WRITE: the row is already active (possibly started early
                    // at AS). Issue the WRITE only once the data is valid
                    // (wr_valid). Sample wdata/byte_en LIVE here - by now the
                    // 68000 has driven them. This is what removes the write
                    // wait state: the activate overlapped the CPU's data-drive
                    // delay instead of starting after it.
                    sdram_ba <= cur_bank;
                    set_cmd(CMD_WRITE);
                    sdram_dqm <= ~byte_en;
                    state     <= S_WR_DONE;   // dq_out/dq_oe come from above
                end
                // else (write, data not yet valid): hold here with row open,
                // waiting for wr_valid. No command issued (NOP), no timeout -
                // the CPU will assert data strobes within a couple of clocks.
            end
            S_RD_WAIT: begin
                if (timer > 1) timer <= timer - 1'b1;
                else state <= S_RD_DONE;
            end
            S_RD_DONE: begin
                // rdata is captured by the unconditional pad register above, on
                // this very edge. ack is registered, so the requester sees it
                // one cycle from now with that value standing on rdata.
                ack   <= 1'b1;
                state <= S_ACK_WAIT;          // row stays OPEN; wait req low
            end
            // Wait for the requester to drop req before accepting a new access.
            // Prevents a lingering req (deasserted a cycle after ack) from being
            // re-accepted with stale cur_we/data - which would hang a following
            // read behind a phantom write, or vice versa.
            S_ACK_WAIT: begin
                if (!req) state <= S_IDLE;
            end
            S_WR_DONE: begin
                ack   <= 1'b1;
                state <= S_ACK_WAIT;          // row stays OPEN; wait req low
            end
            // ---------------- REFRESH ----------------
            S_REF_PRE: begin
                if (timer != 0) timer <= timer - 1'b1;
                else begin
                    set_cmd(CMD_REFRESH);
                    timer <= T_RFC[3:0];
                    state <= S_REFRESH;
                end
            end
            S_REFRESH: begin
                if (timer != 0) timer <= timer - 1'b1;
                else state <= S_IDLE;
            end
            default: state <= S_IDLE;
            endcase
        end
    end

endmodule
