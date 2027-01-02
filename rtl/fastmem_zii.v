`timescale 1ns / 1ps
`default_nettype none
//
// fastmem_zii.v -- Zorro II autoconfig fast RAM for the Spitfire 2000.
//
// PORTED FROM base64_gateware (rtl/base64_fx68k/fastmem_zii.v), where it is
// tested against the same sdram_ctrl interface. The autoconfig ladder, the
// slot bitmap, the dense packing and the bridge FSM are that design's; the
// comments explaining WHY each one is shaped the way it is are kept verbatim
// because every one of them records something that was measured, not guessed.
//
// WHAT CHANGED FOR REV 3A, and why:
//
//  * a[31:1] -> a[23:1]. base64 drives an fx68k SOFT core with a full 32-bit
//    internal address; the SF2000 has a real MC68SEC000 whose package has A23
//    down to A0 and nothing above. Every `a[31:24] == 8'h00` guard existed to
//    stop $01E8xxxx aliasing onto $00E8xxxx, which cannot happen here, so they
//    are gone rather than tied off.
//
//  * The $08000000 CPU-space window is GONE, along with CPUSPACE_EN. There is
//    no A24-A31 to decode it with. That also removes the {1'b1, a[23:1]} half
//    of the SDRAM map.
//
//  * SDRAM is 16 MB (8M x 16, IS42S16800J) here, not base64's 32 MB, so the
//    map loses its top half. saddr stays 24 bits to match sdram_ctrl's port,
//    but bit 23 is always 0 and the controller does not decode it at
//    ROW_BITS=12 anyway.
//
//  * THE LADDER STARTS WHERE THE DIP SWITCH SAYS. base64 always opens at 8 MB.
//    Here S1 selects the requested size and the fallback walks DOWN from
//    there, so a 4 MB strap offers 4M, then 2M, then 1M, and never claims more
//    than was asked for.
//
//  * fm_active is gone. It told base64_top to open the switchable CBTs so a
//    CPU<->SDRAM cycle never reached the motherboard. The SF2000 achieves the
//    same thing two ways it already has: main_top withholds AS_MB for any
//    cycle we answer (so Gary never decodes it), and U7 is disabled on fast
//    RAM cycles, which is what the rev 3A README means by "the FPGA sources
//    D0-D15_3V3 from the SDRAM itself".
//
// SIZE STRAP. S1 is four switches with RN1 pulling all four up, and the README
// fixes "all switches OFF, or the switch not fitted at all, means 8 MB". So an
// OPEN line counts as present and the size is a POPCOUNT -- which is what makes
// it order-independent, as asked: it does not matter which switch you close,
// each one you close removes 2 MB.
//
//   4 lines open   8 MB      (default, and the unfitted-switch case)
//   3 open         6 MB      -> announced as 2 MB + 4 MB, see OFFER_S4
//   2 open         4 MB
//   1 open         2 MB
//   0 open         0 MB      -> announce nothing, pass CFGIN straight through
//
// SIX MEGABYTES IS NOT A ZORRO II SIZE. The codes are powers of two, so 6 MB
// goes out as two boards. The order matters and is not arbitrary: the 2 MB half
// must be offered BEFORE the 4 MB half because of a Kickstart config-overflow
// bug, per gottagofast. That is why OFFER_S4 exists as a separate state after
// OFFER_2M rather than the pair being offered largest-first.
//
module fastmem_zii #(
    parameter [15:0] MFG_ID  = 16'h144A,    // same manufacturer id as base64
    parameter [7:0]  PROD_ID = 8'd14,       // 5194/14 = SF2000 fast RAM
    parameter [31:0] SERIAL  = 32'd0
)(
    input  wire        clk,
    input  wire        reset,        // active high
    // The Amiga's /RESET line, synchronised, ACTIVE HIGH. Used ONLY to set
    // ovl below -- see the OVL block for why `reset` alone is not enough.
    input  wire        rst_amiga,

    // ---- size strap -------------------------------------------------------
    input  wire [3:0]  ramsz_n,      // S1 via RN1: 1 = switch OFF/open

    // ---- Amiga bus, already in the clk domain -----------------------------
    input  wire        cfgin_n,
    input  wire        as_n,       // the CPU's /AS. AUTOCONFIG USES THIS ALONE.
    // A Zorro II master's cycle addressing us, active low. main_top derives it
    // from dma_active and the master's /AS on AS_MB. It is SEPARATE from as_n
    // on purpose: the memory window answers either cycle, but autoconfig must
    // answer the CPU only. A master has no business in $E8xxxx, and letting a
    // DMA cycle reach the ladder could shut the board up or reassign its base
    // mid-session. Rev 2B is no guide here -- its fastram had no autoconfig
    // inside it, so the two qualifiers never had to be kept apart.
    input  wire        dma_n,
    input  wire        uds_n,
    input  wire        lds_n,
    input  wire        rw,           // 1 = read
    input  wire [23:1] a,
    input  wire [15:0] d_in,

    // ---- to main_top's muxes ----------------------------------------------
    // fm_sel_addr is decoded from the ADDRESS ONLY and is NOT qualified with
    // AS, covering the memory window AND the autoconfig space. main_top needs
    // it for two things that both have to be ready before AS falls:
    //   * AS_MB, for the reason main_top's own comment gives -- qualifying the
    //     OR terms with AS changes nothing logically but drags the path
    //     through the whole address comparator, which cost 2.9 -> 11.2 ns on
    //     rev 2B.
    //   * the U7 request. Gating it on AS instead would drop the transceiver
    //     to T_IDLE in every gap between cycles, and the handoff FSM spends
    //     DEAD+2 clocks on T_IDLE -> T_FPGA even though U7 is off in both --
    //     five wasted clocks on every fast RAM access, against a read that
    //     only takes about six.
    output wire        fm_sel_addr,
    output wire        fm_space,     // this cycle is fast RAM: withhold AS_MB
    // Completion during a DMA cycle. main_top turns this into an open-collector
    // pull on DTACK_MB: U6 channel 2's /OE is strapped to GND, so that ball is
    // wired to the live Amiga /DTACK at all times with no isolation -- it may
    // be driven 0 or released, never driven 1.
    output wire        fm_ack_dma,
    output reg  [15:0] fm_dout,
    output reg         fm_dtack_n,
    output reg         cfgout_n,

    // ---- autoconfig slave --------------------------------------------------
    output wire        fm_ac_access,
    output wire [3:0]  fm_ac_dout,   // nibble on D15:12
    output wire        fm_ac_oe,
    output wire        fm_ac_dtack_n,

    // ---- to sdram_ctrl ------------------------------------------------------
    output wire        req,
    output wire        we,
    output wire [23:0] saddr,        // word address; bit 23 always 0 here
    output wire [15:0] wdata,
    output wire [1:0]  byte_en,
    output wire        wr_valid,
    input  wire        ack,
    input  wire [15:0] rdata,
    input  wire        sdram_ready,

    // ---- mapROM, for JP3 later ----------------------------------------------
    input  wire        maprom_load,
    input  wire        maprom_active
);

// ---------------------------------------------------------------------------
// Size strap
// ---------------------------------------------------------------------------
wire [2:0] units = {2'b00, ramsz_n[0]} + {2'b00, ramsz_n[1]}
                 + {2'b00, ramsz_n[2]} + {2'b00, ramsz_n[3]};   // 0..4
wire       board_en   = (units != 3'd0);
wire       split_req  = (units == 3'd3);        // 6 MB: 2 MB then 4 MB

// ---------------------------------------------------------------------------
// Autoconfig
// ---------------------------------------------------------------------------
reg        configured;
reg        shutup;
reg [2:0]  ac_state;
reg [7:0]  addr_match;   // owned 1 MB slots in $2..$9

localparam OFFER_8M = 3'd0,
           OFFER_4M = 3'd1,
           OFFER_2M = 3'd2,
           OFFER_1M = 3'd3,
           OFFER_S4 = 3'd4,   // split: the 4M half offered after the 2M half
           DONE     = 3'd5;

// Which rung the ladder starts on. 6 MB enters at OFFER_2M because the split
// pair must go out small-half-first; 0 MB starts at DONE and never speaks.
wire [2:0] first_offer = (units == 3'd4) ? OFFER_8M
                       : (units == 3'd3) ? OFFER_2M
                       : (units == 3'd2) ? OFFER_4M
                       : (units == 3'd1) ? OFFER_2M
                       :                   DONE;

wire ds_n = uds_n & lds_n;

// autoconfig region: $E8xxxx while unconfigured and CFGIN low. The upper-bits
// guard base64 needs is unnecessary here: the CPU has no A24-A31.
// Split into an address-only term and the AS-qualified access, so fm_sel_addr
// can carry the decode without AS in its path.
wire ac_sel_addr = board_en && !cfgin_n && cfgout_n && (a[23:16] == 8'hE8);
wire ac_access   = ac_sel_addr && !as_n;
wire ac_read     = ac_access && rw && !ds_n;

assign fm_ac_access  = ac_access;
assign fm_ac_oe      = ac_read;
assign fm_ac_dtack_n = ~(ac_access && !ds_n);

// size code at register 0x01 per current offer
reg [3:0] size_code;
always @(*) begin
    case (ac_state)
        OFFER_8M: size_code = 4'b0000;   // 8 MB
        OFFER_4M: size_code = 4'b0111;   // 4 MB
        OFFER_2M: size_code = 4'b0110;   // 2 MB
        OFFER_1M: size_code = 4'b0101;   // 1 MB
        OFFER_S4: size_code = 4'b0111;   // 4 MB (split second block)
        default:  size_code = 4'b0000;
    endcase
end

// autoconfig read data (nibble on D15:12), inverted except 00/02/40/42
reg [3:0] ac_nib;
always @(*) begin
    case (a[8:1])
        8'h00: ac_nib = 4'b1110;              // Zorro II, link to mem free pool, no ROM
        8'h01: ac_nib = size_code;
        8'h02: ac_nib = ~PROD_ID[7:4];
        8'h03: ac_nib = ~PROD_ID[3:0];
        8'h04: ac_nib = ~4'b1000;
        8'h05: ac_nib = ~4'b0000;
        8'h08: ac_nib = ~MFG_ID[15:12];
        8'h09: ac_nib = ~MFG_ID[11:8];
        8'h0A: ac_nib = ~MFG_ID[7:4];
        8'h0B: ac_nib = ~MFG_ID[3:0];
        8'h0C: ac_nib = ~SERIAL[31:28];
        8'h0D: ac_nib = ~SERIAL[27:24];
        8'h0E: ac_nib = ~SERIAL[23:20];
        8'h0F: ac_nib = ~SERIAL[19:16];
        8'h10: ac_nib = ~SERIAL[15:12];
        8'h11: ac_nib = ~SERIAL[11:8];
        8'h12: ac_nib = ~SERIAL[7:4];
        8'h13: ac_nib = ~SERIAL[3:0];
        8'h20: ac_nib = 4'b0000;
        8'h21: ac_nib = 4'b0000;
        default: ac_nib = 4'b1111;
    endcase
end

assign fm_ac_dout = ac_nib;

assign req   = fm_req_now || (bstate == B_REQ);
assign we    = ~rw;
assign saddr = saddr_r;

// CFGOUT registered at end-of-cycle (rising edge of AS)
reg as_n_q;
always @(posedge clk) as_n_q <= as_n;
wire as_rise = as_n & ~as_n_q;

// write strobe (leading edge of DS during our AC write)
wire ac_wr = ac_access && !ds_n && !rw;
reg  ac_wr_q;
always @(posedge clk) ac_wr_q <= ac_wr;
wire wr_stb = ac_wr & ~ac_wr_q;

// The high nibble Kickstart writes to reg 0x24/0x25 encodes WHERE in the 8 MB
// window it placed the block. We OR the corresponding slot bits into
// addr_match, following gottagofast's mapping.
always @(posedge clk) begin
    if (reset) begin
        configured <= 1'b0;
        // With no board to announce, come up already shut up so CFGOUT passes
        // the chain along on the first bus cycle instead of stalling it.
        shutup     <= ~board_en;
        ac_state   <= first_offer;
        addr_match <= 8'h00;
        cfgout_n   <= 1'b1;
    end else begin
        // CFGOUT is gated on `shutup` ALONE, not on `configured | shutup`.
        //
        // UPSTREAM BUG, fixed here. `configured` means "I own memory";
        // `shutup` means "I have finished speaking". They are the same thing
        // on every path except one: OFFER_2M with a split pending sets
        // configured and deliberately does NOT set shutup, because the 4 MB
        // half still has to be offered. Gating on `configured | shutup` drops
        // CFGOUT at the end of that first cycle, which kills ac_access and
        // means the second half is never offered at all -- a 6 MB strap comes
        // up as 2 MB, silently.
        //
        // Every terminal path sets shutup (both 0x24 accepts and the 0x26
        // ladder end), so gating on shutup alone changes nothing else. No
        // upstream testbench completes a split pair -- tb_fastmem accepts 8 MB
        // and never reaches OFFER_2M, and tb_fastmem_fallback sets
        // OFFER_SPLIT(1'b0) -- which is why this survived there.
        if (as_rise)
            cfgout_n <= ~shutup;

        if (wr_stb) begin
            case (a[8:1])
                // shut up: KS couldn't place this offer
                8'h26: begin
                    case (ac_state)
                        OFFER_8M: begin ac_state <= OFFER_4M; end
                        OFFER_4M: begin ac_state <= OFFER_2M; end
                        OFFER_2M: begin ac_state <= OFFER_1M; end
                        OFFER_1M: begin shutup <= 1'b1; ac_state <= DONE; end
                        OFFER_S4: begin shutup <= 1'b1; ac_state <= DONE; end
                        default:  begin shutup <= 1'b1; ac_state <= DONE; end
                    endcase
                end
                // base address assigned (high nibble in d_in[15:12] at 0x24)
                8'h24: begin
                    case (ac_state)
                        OFFER_8M: begin
                            addr_match <= 8'hFF;              // all 8 slots
                            configured <= 1'b1; shutup <= 1'b1; ac_state <= DONE;
                        end
                        OFFER_4M: begin
                            case (d_in[15:12])
                                4'h2: addr_match <= addr_match | 8'b00001111;
                                4'h4: addr_match <= addr_match | 8'b00111100;
                                4'h6: addr_match <= addr_match | 8'b11110000;
                                default: ;
                            endcase
                            configured <= 1'b1; shutup <= 1'b1; ac_state <= DONE;
                        end
                        OFFER_2M: begin
                            case (d_in[15:12])
                                4'h2: addr_match <= addr_match | 8'b00000011;
                                4'h4: addr_match <= addr_match | 8'b00001100;
                                4'h6: addr_match <= addr_match | 8'b00110000;
                                4'h8: addr_match <= addr_match | 8'b11000000;
                                default: ;
                            endcase
                            configured <= 1'b1;
                            if (split_req) begin
                                ac_state <= OFFER_S4;        // offer 4M next
                            end else begin
                                shutup <= 1'b1; ac_state <= DONE;
                            end
                        end
                        OFFER_S4: begin
                            case (d_in[15:12])
                                4'h2: addr_match <= addr_match | 8'b00001111;
                                4'h4: addr_match <= addr_match | 8'b00111100;
                                4'h6: addr_match <= addr_match | 8'b11110000;
                                default: ;
                            endcase
                            shutup <= 1'b1; ac_state <= DONE;
                        end
                        OFFER_1M: begin
                            case (d_in[15:12])
                                4'h2: addr_match <= addr_match | 8'b00000001;
                                4'h3: addr_match <= addr_match | 8'b00000010;
                                4'h4: addr_match <= addr_match | 8'b00000100;
                                4'h5: addr_match <= addr_match | 8'b00001000;
                                4'h6: addr_match <= addr_match | 8'b00010000;
                                4'h7: addr_match <= addr_match | 8'b00100000;
                                4'h8: addr_match <= addr_match | 8'b01000000;
                                4'h9: addr_match <= addr_match | 8'b10000000;
                                default: ;
                            endcase
                            configured <= 1'b1; shutup <= 1'b1; ac_state <= DONE;
                        end
                        default: ;
                    endcase
                end
                default: ;
            endcase
        end
    end
end

// ---------------------------------------------------------------------------
// Fast-RAM address decode: which slot does A[23:20] fall in, and do we own it?
// slot index = A[23:20] - 2  (region $2..$9 -> slot 0..7)
// ---------------------------------------------------------------------------
wire [3:0] region    = a[23:20];
wire       in_window = configured && (region >= 4'h2) && (region <= 4'h9);
wire [2:0] slot      = region[2:0] - 3'd2;     // 0..7
wire       owns      = in_window && addr_match[slot];

// ---------------------------------------------------------------------------
// mapROM
//
// Kickstart lives on the motherboard and answers at 7 MHz with wait states,
// while our CPU runs at 42.955 MHz. Roughly 87% of Kickstart cycles are ROM
// fetches, so shadowing the ROM into SDRAM and answering it on-chip is the
// largest speedup left in the design.
//
// Two banks, in the reserved megabyte at SDRAM words 0x400000-0x47FFFF:
//
//   $F80000-$FFFFFF  a[23:19] 11111  boot bank      -> word 0x400000 + a[18:1]
//   $E00000-$E7FFFF  a[23:19] 11100  extended bank  -> word 0x440000 + a[18:1]
//
// DELIBERATELY NOT SHADOWED, and both exclusions matter:
//
//   $E80000-$EFFFFF  11101  the autoconfig space, which is where this very
//                           module answers.
//   $F00000-$F7FFFF  11110  exec scans this range for ROMTAGs -- it is in the
//                           default scan table as the A590-style expansion ROM
//                           bank. Shadowing it with uninitialised SDRAM would
//                           let a stray $4AFC become a Resident structure that
//                           Kickstart tries to InitResident().
//
// Both control bits are cleared by reset, so a machine that does nothing
// behaves exactly as before. maprom_load is also the write protect: with it
// clear the shadow ignores writes exactly like real ROM.
// ---------------------------------------------------------------------------
wire mr_boot = (a[23:19] == 5'b11111);
wire mr_ext  = (a[23:19] == 5'b11100);

// ---------------------------------------------------------------------------
// OVL -- THE RESET OVERLAY
//
// Without this the shadow cannot actually be booted from. At reset the 68000
// fetches SP from $000000 and PC from $000004, and on a stock machine Gary
// maps ROM over $000000 until the first CIA write clears the overlay. With
// only mr_boot and mr_ext in the window, those first two longwords come from
// the SOCKETED ROM via the motherboard's own overlay while everything from
// $F80000 onward comes from the shadow. With a matching image that happens to
// work; put a DIFFERENT Kickstart in U9 and the reset vector and the image
// disagree. rev 2B's flash.v handles this explicitly and so must this.
//
// Cleared by the first CPU WRITE to $BFxxxx, which is what Kickstart does --
// the CIA-A write that drops OVL on a real machine. Matching flash.v:57, the
// condition is address + /AS + R/W with no data strobe, because that is what
// Gary watches. A READ of $BFxxxx leaves it alone, which matters: Kickstart
// reads CIA registers long before it writes one.
//
// as_n is the CPU's /AS used combinationally, so this samples an asynchronous
// input. That is safe HERE and only here: ovl is a one-way latch, so a
// metastable sample can only delay the clear by a clock, and the condition
// holds for the whole cycle. Do not copy this pattern for anything that has to
// be right on the first edge.
// SET BY rst_amiga, NOT BY reset. This module's `reset` is main_top's
// sys_reset, which comes from rst_sr and is driven by !pll_locked alone -- it
// asserts at power-up and on a PLL re-lock and at no other time. Setting ovl
// from that would work exactly once: cleared by the first $BFxxxx write, it
// would stay cleared through every warm reset afterwards, and the CPU would
// re-fetch SP and PC from $000000 with no overlay. Gary re-asserts OVL on
// EVERY reset, so this follows the Amiga's /RESET line instead. Both are ORed
// because sys_reset covers the gap before the arbiter starts driving /RESET
// at power-up.
reg ovl = 1'b1;
always @(posedge clk) begin
    if (reset || rst_amiga)                       ovl <= 1'b1;
    else if ((a[23:16] == 8'hBF) && !as_n && !rw) ovl <= 1'b0;
end

// $000000-$0FFFFF, one megabyte, exactly flash.v's A[23:20] == 0 decode.
//
// sdram_word NEEDS NO CHANGE for this, which is the whole reason the window is
// shaped this way. It is {5'b01000, mr_ext, a[18:1]}: during overlay mr_ext is
// 0, so the cycle is served from BANK 0 -- the same bank as $F80000 -- and
// a[19] is dropped, so $080000-$0FFFFF mirrors onto the same 512 KB. That is
// precisely what flash.v gets from FLASH_A19 = A[19] || OVL, where forcing A19
// high puts the whole 1 MB overlay onto the upper 512 KB Kickstart bank.
//
// WRITES STILL FALL THROUGH to the motherboard, because fm_sel_addr follows
// mr_space, which with maprom_load tied to 0 is read-only. That is correct: a
// write to overlaid ROM goes nowhere on a real machine either, and in practice
// the CPU writes nothing at $00xxxx before clearing OVL -- Kickstart's first
// job is to set up and drop the overlay.
wire mr_ovl  = ovl && (a[23:20] == 4'h0);
wire mr_win  = mr_boot || mr_ext || mr_ovl;

// ---------------------------------------------------------------------------
// REGISTERED WINDOW DECODE
//
// fm_space gates fm_req_now, which reaches the SDRAM controller's S_IDLE logic
// and from there the RAS/CAS/WE command registers. Driving it straight from
// the address put the slot decode plus the controller's row compare into a
// single clock, and on base64 that cost 2992 -> 1354 Dhrystones. Registering
// is safe because the 68000 presents the address at S1, two master clocks
// before AS falls, so a one-clock-old decode is still current when as_n
// arrives -- and it leaves a full clock of margin.
//
// sdram_word deliberately keeps the COMBINATIONAL mr_win. It feeds saddr_r,
// which is itself a register, so that path is already a normal one-clock hop;
// using a registered copy there would put the address two clocks behind and
// eat the whole margin.
reg owns_r, mr_win_r;
always @(posedge clk) begin
    owns_r   <= owns;
    mr_win_r <= mr_win;
end

// rw stays combinational for the same reason `we` does: R/W goes low at S2,
// simultaneously with AS, so a registered copy would still read "read" on a
// write cycle. The address compare is what gets registered.
wire mr_space = mr_win_r && ((rw & maprom_active) | (~rw & maprom_load));

// EITHER cycle reaches the memory window: the CPU's, or a Zorro master's. The
// address, R/W and the data strobes arrive on the same pins in both cases --
// during DMA the master drives them onto the local bus through U4/U5, whose
// FETs are closed whenever OE_ABUS is low, which is whenever the arbiter is
// running. So no second set of inputs is needed, only a second qualifier.
wire cyc_n = as_n & dma_n;

// THE DMA BRANCH IS REGISTERED; THE CPU BRANCH IS NOT.
//
// Qualifying fm_space with the DMA cycle combinationally cost 0.46 ns across
// the whole request region: dma_active_q -> dma_cyc -> dma_n -> cyc_n ->
// fm_space -> fm_req_now -> the b_req mux -> the controller's command decode
// -> RAS/CAS/WE is one clock, and owns_r -> sdram_we_n went from +0.115 to
// -0.344 just from the extra gate in front of fm_space.
//
// Registering the DMA branch ends that chain at a flop. IT COSTS THE CPU PATH
// NOTHING: with maprom tied off mr_space folds away, so fm_space was owns_r &
// ~as_n -- two inputs -- and becomes three with dma_space_r ORed in. A MAX 10
// LCCOMB is a four-input LUT, so it is still ONE level either way.
//
// Recognising a DMA cycle now takes three clk_sys, 17.46 ns, against the
// master's 139.68 ns cycle -- 12.5%, and the address is valid before /AS falls.
reg dma_space_r = 1'b0;
always @(posedge clk) dma_space_r <= (owns_r || mr_space) && !dma_n;

assign fm_space = ((owns_r || mr_space) && !as_n) || dma_space_r;

// Completion, routed to DTACK_MB by main_top. fm_dtack_n is already
// self-qualified by bstate, so the only extra condition is that this is in
// fact a DMA cycle and not the CPU's.
assign fm_ack_dma = ~fm_dtack_n & ~dma_n;

// Everything this module answers, address-only. See the port comment.
assign fm_sel_addr = owns_r || mr_space || ac_sel_addr;

// Dense SDRAM packing: count owned slots below `slot` to get the block's base
// MB offset within SDRAM, so fragmented ownership stays contiguous in RAM.
function [3:0] popcount_below;
    input [7:0] mask;
    input [2:0] upto;    // count bits [upto-1:0]
    integer i;
    begin
        popcount_below = 4'd0;
        for (i=0;i<8;i=i+1)
            if (i < upto && mask[i]) popcount_below = popcount_below + 4'd1;
    end
endfunction

wire [3:0] dense_mb = popcount_below(addr_match, slot);
// SDRAM WORD address. 1 MB = 512K words -> 19-bit word offset = a[19:1].
//
// SDRAM MAP (16 MB device, 8M words -- half of base64's, so no CPU window):
//
//   words 0x000000-0x3FFFFF   bytes  0- 8 MB   Z2 fast RAM
//   words 0x400000-0x47FFFF   bytes  8- 9 MB   RESERVED: mapROM shadow
//   words 0x480000-0x7FFFFF   bytes  9-16 MB   spare
//
// The mapROM MB is reserved here rather than left to chance so a later
// ROM-shadow implementation has somewhere to live that no window can reach.
wire [23:0] sdram_word = mr_win ? {5'b01000, mr_ext, a[18:1]}
                                : {1'b0, dense_mb, a[19:1]};

reg [23:0] saddr_r;
always @(posedge clk) saddr_r <= sdram_word;

// ((rw && !ds_n) || (!rw)) reduces to (!rw || !ds_n): rw=0 gives true in
// both, rw=1 gives !ds_n in both. Same function, one gate instead of three,
// and it sits on the request path that is currently critical.
wire fm_req_now = fm_space && sdram_ready && (bstate == B_IDLE)
                  && (!rw || !ds_n);

// ---------------------------------------------------------------------------
// Bus <-> controller bridge FSM.
//
// Zero-wait-state timing: fm_dtack_n and fm_dout are presented COMBINATIONALLY
// the same cycle the SDRAM ack arrives, and held for the rest of the CPU cycle
// by fm_hold / fm_dout_r. This shaves the last registration clock between the
// SDRAM answering and the CPU seeing DTACK+data. It is safe because:
//  * data (rdata) and DTACK are asserted together in the same cycle, so the
//    CPU never latches DTACK with stale data;
//  * main_top routes fm_dtack_n/fm_dout in only when fm_space is asserted, so
//    there is no effect outside our own cycles;
//  * fm_hold latches the completion so DTACK stays valid from the ack cycle
//    until the CPU raises AS, regardless of ack being a single pulse.
// ---------------------------------------------------------------------------
localparam B_IDLE = 2'd0,
           B_REQ  = 2'd1,
           B_DONE = 2'd2;
reg [1:0]  bstate;

// Write data, byte-enables and wr_valid are driven COMBINATIONALLY from the
// live bus. The controller samples wdata/byte_en at the actual WRITE command
// (gated on wr_valid), by which time the 68000 has driven the data and asserted
// the data strobes -- even though the request started earlier at AS time. On
// reads these are don't-care.
assign wdata    = d_in;
assign byte_en  = ~{uds_n, lds_n};
assign wr_valid = ~ds_n;

reg        fm_hold;          // completion latched until AS rises
reg [15:0] fm_dout_r;        // captured read data (held after ack)

// Combinational outputs: assert the moment ack is seen, or while held.
//
// THE ack_early / rdata_live PORTS ARE DELIBERATELY GONE. base64 takes
// `ack_early ? rdata_live : rdata` to save a clock, and rdata_live is
// `assign rdata_live = sdram_dq` -- the RAW PADS. Latching that into a
// clk_sys register puts a second destination on DQ, on a clock with no
// capture phase, and at 5.820 ns it misses by about 5 ns: the external
// access alone is 4.800 ns of the period, so no placement seed can recover
// it. Measured as 12 violated paths, DQ -> fm_dout_r[*], worst -5.085.
//
// It is an 85 MHz trick. At base64's 11.640 ns there is room for pad ->
// fabric -> flop; here there is not, which is the whole reason sdram_ctrl
// has a fourth PLL output: its own comment says the eye at 5.820 ns is only
// +/-1.76 ns and "there is no single phase". DQ must be captured by that
// unconditional pad register on clk_cap and reached ONLY as `rdata`.
//
// So the handshake is the one sdram_ctrl documents: ack is registered in
// S_RD_DONE and by the time it is high, rdata holds the captured word.
//
// THIS COSTS ONE WAIT STATE PER ACCESS, and that is measured, not estimated.
// tb_dtack counts the wait states a real 68000 inserts; the three modes give
//
//   ack_early + rdata_live   0.714 average   row-hit read 1 wait state
//   ack  (this)              1.709 average   row-hit read 2 wait states
//
// An earlier version of this comment claimed it added no wait state, on the
// reasoning that 5.820 ns is small against a 23.280 ns CPU clock. That is
// wrong: the CPU samples DTACK only at the end of S4 and at each wait-cycle
// boundary, so losing 5.820 ns usually loses a whole CPU clock.
//
// RECOVERING IT is possible and is NOT done here yet. ack_early by itself is
// only a state decode -- pure fabric, no pad path -- so a requester may take
// its TIMING from ack_early while still taking DATA from rdata, which is what
// tb_dtack does in mode 1. The catch is the rdata -> fm_dout_r hop: clk_cap
// launches at 240 deg (3880 ps) and clk_sys latches at 0 deg, so the window
// is 1940 ps and, on the ack_early schedule, that is physically true. Waiting
// for registered ack instead leaves rdata stable for 7760 ps, which means a
// -setup 2 multicycle on that hop is an HONEST exception if it is ever needed.
// Take the faster schedule only with that hop measured, not assumed.
wire ack_hit  = ack;
wire [15:0] ack_dat = rdata;
wire ack_now  = (bstate == B_REQ) && ack_hit;
always @(*) begin
    fm_dtack_n = ~(ack_now | fm_hold);
    fm_dout    = ack_now ? ack_dat : fm_dout_r;
end

always @(posedge clk) begin
    if (reset) begin
        bstate    <= B_IDLE;
        fm_hold   <= 1'b0;
        fm_dout_r <= 16'd0;
    end else begin
        case (bstate)
        B_IDLE: begin
            fm_hold <= 1'b0;
            // Reads start when DS is valid (on a 68000 read, DS asserts with
            // AS, so this is effectively immediate). WRITES start as soon as
            // the cycle is decoded as ours -- at AS time, WITHOUT waiting for
            // DS -- because the 68000 asserts DS (and drives data) one CPU
            // period LATER on writes. Starting the SDRAM activate early lets it
            // overlap that delay; the controller holds off the actual WRITE
            // command until wr_valid. This removes the write wait state.
            if (fm_req_now) bstate <= B_REQ;
        end
        B_REQ: begin
            if (ack_hit) begin
                fm_dout_r <= ack_dat;       // hold data after the ack pulse
                fm_hold   <= 1'b1;          // hold DTACK asserted
                bstate    <= B_DONE;
            end
        end
        B_DONE: begin
            // cyc_n, not as_n: on a DMA cycle it is the MASTER's /AS that ends
            // the transaction. Waiting on as_n alone would free the bridge
            // while the master still had its cycle open.
            if (cyc_n) begin
                fm_hold <= 1'b0;
                bstate  <= B_IDLE;
            end
        end
        default: bstate <= B_IDLE;
        endcase
    end
end

endmodule

`default_nettype wire
