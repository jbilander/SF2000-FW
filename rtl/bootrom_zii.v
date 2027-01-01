`timescale 1ns / 1ps
`default_nettype none
//
// bootrom_zii.v -- Zorro II autoconfig DIAG ROM window, SF2000 rev 3A
//
// Ported from base64_gateware/rtl/base64_fx68k/turbomem_zii.v. Two changes and
// no more: the a[31:24]==$00 aliasing guards are gone, because base64's fx68k
// is a soft core that drives A31-A24 and the SF2000's socketed MC68SEC000
// physically has 23 address pins; and the comments now describe a MAX 10 under
// Quartus rather than an ECP5 under Diamond. The autoconfig negotiation, the
// DIAG vector reasoning and the mapROM control register are untouched -- they
// were worked out on hardware and this is not the place to re-litigate them.
//
// The THIRD board in the CFGIN/CFGOUT daisy chain, after fastmem_zii. A 64 KB
// Zorro II I/O board carrying nothing but a block-RAM ROM image, so that
// expansion.library copies our DiagArea into RAM and calls DiagPoint. That is
// the whole point of the board: DiagPoint is where turbomem_add() runs and
// hands the $08000000 window to exec with AddMemList().
//
// Chain: cfgin(pin) -> fastmem_zii -> bootrom_zii -> cfgout(pin)
//
// Structure follows autoconfig_zii.v (nybble registers, base capture at
// $48/$4A, CFGOUT registered on the rising edge of AS) and fastmem_zii.v
// (the $00 guard on the upper address byte, the REGISTERED window decode,
// the internal-mux slave interface). It deliberately does NOT touch either
// of those modules — fastmem_zii's autoconfig stays welded to its OFFER_SPLIT
// size negotiation, exactly as the handover requires.
//
// ---------------------------------------------------------------------------
// WHY THE ROM IMAGE SITS AT WINDOW OFFSET 0 AND DIAG_VEC IS $0000
// ---------------------------------------------------------------------------
// er_InitDiagVec is a BYTE offset from the board base, NOT a word offset.
// Three independent sources agree:
//
//   * RKM Libraries, "Events At DIAG Time", worked example: er_InitDiagVec
//     reads $0080 and the DiagArea hex dump is shown at board offset $0080.
//   * The RKM sample source codes the vector as (DiagStart-RomStart), and
//     asserts the preceding ExpansionRom+ExpansionControl block is exactly
//     $80 BYTES ("IFNE *-RomStart-$80 / FAIL").
//   * UAE's expansion.c writes er_InitDiagVec = $1000 and memcpy()s the
//     DiagArea to expamem + 0x1000 — a byte offset — and that bootrom works
//     on real Kickstarts 1.3 through 3.1.
//
// The "word offset" claim comes from a comment in Commodore's own
// libraries/configregs.i. That comment is wrong, and it is an easy trap: it
// is the only place the word reading appears, and it reads authoritatively.
//
// Rather than rely on winning that argument, the default here is immune to
// it: the ROM image starts at window offset 0 and DIAG_VEC is $0000, so the
// byte and word readings resolve to the SAME address. Nothing to get wrong.
//
// If a zero vector ever proves a problem (no documented special case for it,
// but it is untrodden ground), the fallback needs NO change to this module:
// prepend $80 bytes — 64 lines of "0000" — to the .mem file in the Makefile
// and set DIAG_VEC = 16'h0080. That is the RKM-canonical layout and it costs
// no extra decode logic, just a longer image.
//
// ---------------------------------------------------------------------------
// TIMING: THE WINDOW DECODE IS REGISTERED, FOR THE REASON fastmem_zii GIVES
// ---------------------------------------------------------------------------
// rom_win_r is a registered copy of the two eight-bit comparators. br_space
// then ANDs it with the LIVE as_n, so the decode is one clock old but the
// assertion is not delayed relative to AS — the same construction fastmem_zii
// uses for fm_space, and safe for the same reason: the 68000 presents the
// address at S1, two master clocks before AS falls.
//
// The M9K address comes from the LIVE a[], because the block RAM's address
// port is itself a register — that is already a normal one-clock hop, and
// using the registered decode there would put it two clocks behind.
//
module bootrom_zii #(
    // ROM_FILE IS DECLARED FIRST AND LEFT UNTYPED ON PURPOSE. In an ANSI
    // parameter port list a declaration that omits its data type can inherit
    // the type of the one before it. Sitting behind
    // "parameter integer ROM_AWID = 12" this string risked being coerced to a
    // 32-bit integer, which truncates "bootrom.mem" (88 bits) to its low four
    // characters. With nothing typed in front of it there is nothing to
    // inherit. sd_subsystem.v gets this right by accident -- ROM_INIT_FILE is
    // its only parameter, so it has no typed neighbour.
    parameter        ROM_FILE  = "bootrom.mem",

    parameter [15:0] MFG_ID    = 16'h144A, // 5194 - OAHR, same as the others
    parameter [7:0]  PROD_ID   = 8'd14,    // 5194/14 = Base64 AutoConfig ROM.
                                           // base64_top.sv overrides this; its
                                           // allocation block is the authority
                                           // for all three IDs.
    parameter [31:0] SERIAL    = 32'd0,

    // er_Type low nybble: {chained, size[2:0]}. 0001 = 64 KB, not chained.
    // 64 KB is the smallest a Zorro II board may ask for.
    parameter [3:0]  SIZE_NIB  = 4'b0001,

    // er_Flags, UNINVERTED. $C0 = prefers expansion space, cannot be shut up.
    // This is the value the RKM ROM-board example uses and the value
    // autoconfig_zii.v already carries for the SD card. The $4C shut-up
    // register is still implemented below regardless — advertising "can't be
    // shut up" and then honouring it anyway costs nothing and cannot hurt.
    parameter [3:0]  FLAGS_NIB = 4'b1100,

    // er_InitDiagVec -- BYTE offset from board base to the DiagArea.
    //
    // $2000 rather than $0000, and NOT because zero is broken. BOTH VALUES
    // WERE TESTED ON HARDWARE AND BOTH WORK: KS 1.3 and KS 3.1.4 each
    // follow a zero vector and call DiagPoint.
    //
    // One round of bring-up produced a board that enumerated correctly at
    // its assigned base while DiagPoint never ran, and this field was
    // blamed for it. The build that fixed it changed several things at
    // once and the actual cause was NEVER ESTABLISHED. Do not read a fix
    // into this parameter. If DiagPoint is not running, the things worth
    // eliminating first are which image is really in the bitstream (dump
    // the first two words at the board base and compare da_Size against
    // what the build reported) and whether synthesis re-ran at all -- a
    // new .mem on its own does not necessarily make Quartus rebuild.
    //
    // $2000 is kept only because every real board uses a non-zero vector --
    // the RKM example $0080, UAE $1000, the SF2000 $0001 -- and there is no
    // reason to be the only one that does not. It costs nothing: the image
    // already mirrors every ROM_WORDS*2 = $2000 bytes through the 64 KB
    // window, so board+$2000 returns rom[0] with no decode change.
    //
    // It is also immune to the byte-versus-word reading of this field,
    // since a word-offset reader lands on board+$4000, which mirrors to
    // rom[0] as well. That question is settled -- it is a BYTE offset; see
    // sd_subsystem.v, whose header records the SF2000's $0001 as meaning
    // odd byte addresses on D[7:0] -- but the immunity is free, so keep it.
    // Any multiple of $2000 works while twice it still fits in the window.
    parameter [15:0] DIAG_VEC  = 16'h2000,

    // ROM depth in WORDS, as a power of two. 12 -> 4096 words = 8 KB, which on
    // the 10M04 is about 8 of its 21 M9K blocks (193,536 RAM bits total).
    //
    // bootrom.mem is 227 words -- the base64 comment said 101, so it has grown
    // -- making 4096 an 18x headroom that costs well over a third of the
    // device's block RAM. 9 (512 words) would fit with room and cost one M9K.
    // It is LEFT AT 12 FOR THE FIRST PORT deliberately: this is a working
    // design being moved, and resource trimming is an optimisation to make
    // against a real fitter report rather than a guess. Note if you do change
    // it that DIAG_VEC's mirroring argument still holds for any power of two
    // (the window repeats every ROM_WORDS*2 bytes, and $2000 is a multiple of
    // every candidate), but the $F000 status page then overlaps a ROM mirror,
    // so check that the status mux still wins before trusting it.
    //
    // CHECK THE FITTER REPORT AFTER CHANGING THIS. Block RAM is contended in
    // this design once the SD driver ROM arrives, not free space.
    parameter integer ROM_AWID = 12,

    // Master clocks from AS to DTACK on a ROM cycle. base64 ran this at 85.13
    // MHz where 7 clocks is about 82 ns; on the SF2000's 171.818 MHz grid the
    // same 7 is 40.7 ns, roughly 1.75 CPU clocks. That is still many times what
    // the memory needs -- the M9K answers in one clock -- so the count is left
    // alone rather than scaled to preserve the wall-clock figure. DTACK
    // arriving earlier than required is never a problem; arriving before the
    // data is valid would be, and 7 clocks is nowhere near that.
    //
    // Note the field is [2:0], so 7 is the ceiling. Widen it before trying to
    // restore the ~82 ns. The diag area is read ONCE, at boot. Do not optimise
    // it in either direction without a reason.
    parameter [2:0]  ACK_CLKS  = 3'd7,

    // ERTF_DIAGVALID in er_Type. base64 hardcodes this set, because its ROM
    // image is the whole point of the board there.
    //
    // ON THE SF2000 IT DEFAULTS OFF, and that is a safety interlock, not a
    // preference. With it set, Kickstart follows er_InitDiagVec and EXECUTES
    // whatever the image holds. rtl/bootrom.mem is still base64's image
    // byte for byte, and it calls turbomem_add() -- base64's own C function --
    // which does AddMemList() on TURBO_BASE $08000000 -- 16 MB that exists on
    // base64 because fx68k drives A31-A24, and that DOES NOT EXIST HERE. Run
    // that image on an SF2000 and exec allocates from nothing.
    //
    // mapROM does not need DiagPoint at all: maprom.c is a CLI tool that finds
    // the board through ConfigDev and writes the control register. So leave
    // this off until a correct image exists, which is also when the SD driver
    // ROM arrives and genuinely needs DiagPoint.
    parameter        DIAG_EN   = 1'b0,

    // Publish four read-only status words at window offset $F000. The ROM is
    // ROM_WORDS*2 bytes mirrored through the 64 KB window, so the top 4 KB is
    // spare and expansion.library never reads above $4000. Costs one 4-bit
    // compare and a 4:1 mux.
    parameter        STATUS_EN = 1'b1
)(
    input  wire        clk,          // 171.818182 MHz clk_sys (NTSC 24x)
    input  wire        reset,        // active high (ext_reset)

    // ---- Amiga bus (the real 68000's pins, already in the clk domain) ----
    input  wire        cfgin_n,      // from fastmem_zii's CFGOUT, not the pin
    input  wire        as_n,
    input  wire        uds_n,
    input  wire        lds_n,
    input  wire        rw,           // 1 = read
    input  wire [23:1] a,            // the MC68SEC000's whole address bus
    input  wire [15:0] d_in,         // local 3V3 data bus, write data
    input  wire [63:0] status_i,     // four words, low word at $F000

    // ---- ROM window slave (-> base64_top muxes) ----
    output wire        br_space,    // this cycle belongs to the ROM window
    output reg  [15:0] br_dout,     // ROM read data
    output wire        br_dtack_n,  // internal DTACK for ROM cycles
    output wire        br_active,   // isolate CBTs this cycle (optional)

    // ---- autoconfig slave (KS reads/writes our $E8 space) ----
    output wire        br_ac_access,
    output wire [3:0]  br_ac_dout,
    output wire        br_ac_oe,
    output wire        br_ac_dtack_n,

    // ---- chain + debug ----
    output reg         cfgout_n,     // to the CFGOUT pin
    output wire [7:0]  br_base,     // assigned A23:A16, for Reveal
    output wire        br_configured,

    // ---- mapROM control, to fastmem_zii ----
    output wire        maprom_load,
    output wire        maprom_active,
    // rom_loader pulses this for one clock when an image has been copied into
    // the shadow AND verified by reading it back. It SETS mr_ctrl[1] rather
    // than driving maprom_active directly: a level would pin mapROM on for
    // ever and the maprom CLI tool could never clear it before a reflash.
    //
    // It is also why this is here rather than an OR in main_top. maprom_active
    // feeds fastmem's mr_space, which is mr_win_r & rw & active & load --
    // exactly four inputs and one LCCOMB. A fifth makes it two levels, and
    // that is the level whose removal took the design from ten violated paths
    // to +0.344 ns. Setting the register costs nothing.
    input  wire        set_active,

    // ADDRESS-ONLY window decode, the counterpart of fastmem_zii's
    // fm_sel_addr. main_top needs to know "this address is ours" independently
    // of whether a cycle is running, for two jobs: keeping /AS off the
    // motherboard, and not forwarding the motherboard's DTACK back to the CPU.
    // br_space cannot serve because it is qualified by as_n. The $E8 config
    // space is deliberately NOT included -- fm_sel_addr already covers it for
    // the whole chain, and claiming it twice would be redundant.
    output wire        br_sel_addr
);

localparam integer ROM_WORDS = (1 << ROM_AWID);

reg [7:0] base;
reg       configured;
reg       shutup;

assign br_base       = base;
assign br_configured = configured;

wire ds_n = uds_n & lds_n;

// ---------------------------------------------------------------------------
// Autoconfig space: $E8xxxx while CFGIN is low and we have not yet dropped
// CFGOUT.
//
// THE a[31:24]==$00 GUARD IS GONE, and it is not an oversight. base64 needs it
// because fx68k is a soft core that drives all of A31-A24, so $01E8xxxx and
// every other alias would otherwise land on the config registers. The SF2000
// has a real MC68SEC000 in a socket: it has 23 address pins and PHYSICALLY
// CANNOT present an alias. There is nothing to guard against, and keeping a
// comparison against bits that do not exist would mean inventing them.
// fastmem_zii.v dropped all six of its equivalents for the same reason.
// ---------------------------------------------------------------------------
wire ac_access = !cfgin_n && cfgout_n
                 && (a[23:16] == 8'hE8) && !as_n;
wire ac_read   = ac_access && rw && !ds_n;

assign br_ac_access  = ac_access;
assign br_ac_oe      = ac_read;
assign br_ac_dtack_n = ~(ac_access && !ds_n);

// ---------------------------------------------------------------------------
// Read registers. Nybbles on D15:12, INVERTED except $00, $02, $40, $42.
// a[6:1] indexes the $00..$7E register set, so it repeats every 128 bytes
// through $E8xxxx — which is what a real board does.
// ---------------------------------------------------------------------------
reg [3:0] ac_nib;
always @(*) begin
    case (a[6:1])
        6'h00: ac_nib = {3'b110, DIAG_EN};  // (00) 11 = Zorro II
                                            //      0  = do NOT add to mem list
                                            //      DIAG_EN = ERTF_DIAGVALID
        6'h01: ac_nib = SIZE_NIB;           // (02) not chained, 64 KB
        6'h02: ac_nib = ~PROD_ID[7:4];      // (04) product number
        6'h03: ac_nib = ~PROD_ID[3:0];      // (06)
        6'h04: ac_nib = ~FLAGS_NIB;         // (08) er_Flags
        6'h05: ac_nib = ~4'b0000;           // (0A)
        6'h08: ac_nib = ~MFG_ID[15:12];     // (10) manufacturer
        6'h09: ac_nib = ~MFG_ID[11:8];      // (12)
        6'h0A: ac_nib = ~MFG_ID[7:4];       // (14)
        6'h0B: ac_nib = ~MFG_ID[3:0];       // (16)
        6'h0C: ac_nib = ~SERIAL[31:28];     // (18) serial number
        6'h0D: ac_nib = ~SERIAL[27:24];     // (1A)
        6'h0E: ac_nib = ~SERIAL[23:20];     // (1C)
        6'h0F: ac_nib = ~SERIAL[19:16];     // (1E)
        6'h10: ac_nib = ~SERIAL[15:12];     // (20)
        6'h11: ac_nib = ~SERIAL[11:8];      // (22)
        6'h12: ac_nib = ~SERIAL[7:4];       // (24)
        6'h13: ac_nib = ~SERIAL[3:0];       // (26)
        6'h14: ac_nib = ~DIAG_VEC[15:12];   // (28) er_InitDiagVec
        6'h15: ac_nib = ~DIAG_VEC[11:8];    // (2A)
        6'h16: ac_nib = ~DIAG_VEC[7:4];     // (2C)
        6'h17: ac_nib = ~DIAG_VEC[3:0];     // (2E)
        6'h20: ac_nib = 4'b0000;            // (40) no interrupts, NOT inverted
        6'h21: ac_nib = 4'b0000;            // (42) NOT inverted
        default: ac_nib = 4'b1111;          // raw F -> reads back as 0
    endcase
end
assign br_ac_dout = ac_nib;

// ---------------------------------------------------------------------------
// CFGOUT, registered at end-of-cycle so the $E8 decode is stable for the
// whole bus cycle in which we become configured / shut up.
// ---------------------------------------------------------------------------
reg as_n_q;
always @(posedge clk) as_n_q <= as_n;
wire as_rise = as_n & ~as_n_q;

// Write strobe: leading edge of DS during one of our autoconfig writes.
wire ac_wr = ac_access && !ds_n && !rw;
reg  ac_wr_q;
always @(posedge clk) ac_wr_q <= ac_wr;
wire wr_stb = ac_wr & ~ac_wr_q;

always @(posedge clk) begin
    if (reset) begin
        configured <= 1'b0;
        shutup     <= 1'b0;
        base       <= 8'h00;
        cfgout_n   <= 1'b1;
    end else begin
        if (as_rise)
            cfgout_n <= ~(configured | shutup);

        if (wr_stb) begin
            case (a[6:1])
                6'h24: begin                 // ($48) written second, latches
                    base[7:4]  <= d_in[15:12];
                    configured <= 1'b1;
                end
                6'h25: base[3:0] <= d_in[15:12];  // ($4A) written first
                6'h26: shutup    <= 1'b1;         // ($4C) shut up
                default: ;
            endcase
        end
    end
end

// ---------------------------------------------------------------------------
// ROM window decode
//
// MUST be gated on `configured`. Before configuration base is $00, and an
// ungated compare would claim $0000xxxx — the exception vector table — from
// the first instruction fetch after reset. That is a dead machine with no
// diagnostics, which is exactly what the bring-up stages exist to avoid.
//
// Not gated on `shutup`: if we were shut up we never got a base, so
// `configured` is already false. (fastmem_zii sets shutup alongside
// configured purely to drop CFGOUT and end its negotiation; a single-offer
// board like this one does not need that.)
// ---------------------------------------------------------------------------
// Second of the two a[31:24] guards dropped for rev 3A -- see the autoconfig
// decode above for why there is nothing left to alias.
wire br_win = configured && (a[23:16] == base);
assign br_sel_addr = br_win;

reg rom_win_r;
always @(posedge clk) rom_win_r <= br_win;

assign br_space  = rom_win_r && !as_n;
assign br_active = br_space;

// ---------------------------------------------------------------------------
// The ROM itself
//
// $readmemh wants one word per line, four hex digits, big-endian — which is
// exactly what the existing Makefile's hexdump '2/1 "%02x"' produces, and why
// it must stay '2/1' and not '1/2'.
//
// The image is ROM_WORDS deep but bootrom.mem is only 101 lines, so the
// image MIRRORS every ROM_WORDS*2 bytes through the 64 KB window. Harmless —
// expansion.library only ever looks at the first copy — but worth knowing if
// you are staring at a memory dump wondering why the DiagArea repeats.
//
// Words past the end of the file are left at whatever the tool defaults to.
// Synplify zero-fills; Icarus leaves them X. Nothing reads them.
//
// THE DECLARATION BELOW IS DELIBERATELY THE SAME SHAPE AS sd_subsystem.v's,
// which is the one ROM in this project known to load from impl1/ on real
// hardware. A bare "initial $readmemh(...)" with no begin/end, no `ifdef and
// no ramstyle attribute. If M9K inference ever needs forcing, add
// (* syn_romstyle = "block_rom" *) back -- but change one thing at a time and
// confirm against the block RAM count, because a ROM that quietly falls into
// LUTs and a ROM that quietly loads no data look identical from the Amiga.
//
// If you would rather not depend on the tool's zero-fill at all, pad
// bootrom.mem to ROM_WORDS lines of "0000" in the Makefile -- the four-hex-
// digit check already there will pass, and this becomes a non-question.
// ---------------------------------------------------------------------------
reg [15:0] rom [0:ROM_WORDS-1];
initial $readmemh(ROM_FILE, rom);

reg [15:0] rom_q;
always @(posedge clk) rom_q <= rom[a[ROM_AWID:1]];

// Status window. Registered alongside rom_q so both arrive together and the
// output mux below is a plain select, not a second timing path.
//
//   +$F000  magic $544D        read-only
//   +$F002  flags              read-only
//   +$F004  resets needed      read-only
//   +$F006  ms to boot         read-only
//   +$F008  mapROM control     READ/WRITE
//   +$F00A..            reserved, read as zero
//
// The mapROM control register needs a key. A stray write of 0 is harmless,
// but a stray write with bit 1 set would switch Kickstart fetches over to an
// SDRAM shadow that has not been filled -- the next instruction fetch is
// garbage and the machine is gone with no diagnostic. Requiring $5A in the
// high byte means only a deliberate write can do it.
//
//   move.w #$5A01,base+$F008    load:   writes to the ROM banks -> shadow
//   move.w #$5A02,base+$F008    active: reads from the banks    -> shadow
//   move.w #$5A00,base+$F008    off
//
// Both bits clear on reset, so a machine that never writes here behaves
// exactly as it did before mapROM existed.
localparam [7:0] MAPROM_KEY = 8'h5A;

wire       status_hit = STATUS_EN && (a[15:12] == 4'hF);
reg        status_sel;
reg [15:0] status_q;
reg  [1:0] mr_ctrl = 2'b00;      // {active, load}

assign maprom_load   = mr_ctrl[0];
assign maprom_active = mr_ctrl[1];

always @(posedge clk) begin
    status_sel <= status_hit;
    if (a[3])
        status_q <= (a[2:1] == 2'd0) ? {14'd0, mr_ctrl} : 16'h0000;
    else
        status_q <= status_i[{a[2:1], 4'b0000} +: 16];
end

// Write strobe on the leading edge of DS, same shape as the autoconfig one.
wire ctrl_wr = status_hit && !ds_n && !rw && (a[3:1] == 3'd4);
reg  ctrl_wr_q;
always @(posedge clk) ctrl_wr_q <= ctrl_wr;
wire ctrl_stb = ctrl_wr & ~ctrl_wr_q;

always @(posedge clk) begin
    if (reset)
        mr_ctrl <= 2'b00;
    else if (ctrl_stb && (d_in[15:8] == MAPROM_KEY))
        mr_ctrl <= d_in[1:0];          // a CPU write always wins
    else if (set_active)
        mr_ctrl[1] <= 1'b1;            // loader verified the image
end

// ---------------------------------------------------------------------------
// DTACK for ROM cycles, and the read data hold.
//
// br_space already carries !as_n, so the counter self-clears when the core
// negates AS and DTACK is held for exactly the rest of the cycle. Writes into
// the window are acknowledged and discarded: a window that answers reads but
// hangs on a stray write is a worse failure than one that quietly ignores it.
// ---------------------------------------------------------------------------
reg [2:0] ack_cnt;
reg       br_hold;

always @(posedge clk) begin
    if (reset || !br_space) begin
        ack_cnt  <= 3'd0;
        br_hold <= 1'b0;
    end else begin
        if (ack_cnt != ACK_CLKS) ack_cnt  <= ack_cnt + 3'd1;
        else                     br_hold <= 1'b1;
    end
end

assign br_dtack_n = ~br_hold;

// Freeze the M9K output once the cycle is acked, so br_dout cannot move
// under the core between DTACK and the core's latch point.
always @(posedge clk) begin
    if (!br_hold) br_dout <= status_sel ? status_q : rom_q;
end

endmodule

`default_nettype wire
