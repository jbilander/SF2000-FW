`timescale 1ns/1ps
// Simulation-only stand-in for the Quartus ALTPLL instance, 24x / CL3 build.
// Free-running at the PAL grid rate, like pll85_sim.v; it does not track
// inclk0, which is fine because grid_locked gates only the LED and not the
// SDRAM path.
//
// The phases are what this stub exists to get right, because they are what the
// model's tIS/tIH checks and the read path are actually sensitive to. Two of
// them matter now instead of one:
//
//   c0  450.00 deg  SDRAM clock pin        70 VCO taps
//   c3  237.86 deg  read-data capture      37 VCO taps
//
// PHASE IS FREQUENCY-INDEPENDENT, which is why these are written in degrees and
// not in nanoseconds. A tap is one eighth of a VCO period and the VCO tracks
// the input, so a tap count is a fixed fraction of the output period at both
// PAL and NTSC: 70 taps is 70/8 VCO periods, and with C0 = 7 one output period
// is 7 VCO periods, so 70 taps = 1.25 output periods = 450 deg exactly. The
// same reasoning gives c3 = 37 taps = 0.6607 periods = 237.86 deg. Written as ps
// here would silently be a PAL-only stub.
//
// Get a sign or a wrap wrong and reads come back as garbage or the model's tIS
// check fires -- which is the point of modelling it at all.
module pll171 (
    input  areset,
    input  inclk0,
    output c0,          // 171.8 MHz at +450.00 deg, out to the SDRAM
    output c1,          //  42.9 MHz
    output c2,          // 171.8 MHz at 0 deg, internal logic
    output c3,          // 171.8 MHz at +237.86 deg, read-data capture
    output locked
);
    // PAL: 7.09379 MHz x 24 = 170.25096 MHz
    localparam real PERIOD = 5.8730;        // 1000/170.25096
    localparam real HALF   = PERIOD / 2.0;
    localparam real CPUPER = PERIOD * 4.0;  // 42.56274 MHz, 6x

    localparam real SHIFT0 = PERIOD * 450.00 / 360.0;   // 7.341 ns at PAL
    localparam real SHIFT3 = PERIOD * 237.86 / 360.0;   // 3.880 ns at PAL

    reg r0 = 1'b0, r1 = 1'b0, r2 = 1'b0, r3 = 1'b0;

    always #(HALF)   r2 = ~r2;      // rises at HALF, HALF+PERIOD, ...
    always #(CPUPER/2.0) r1 = ~r1;  // 42.562740 MHz

    initial begin
        #(SHIFT0);
        forever #(HALF) r0 = ~r0;   // rises SHIFT0 after c2
    end
    initial begin
        #(SHIFT3);
        forever #(HALF) r3 = ~r3;   // rises SHIFT3 after c2
    end

    assign c0 = r0;
    assign c1 = r1;
    assign c2 = r2;
    assign c3 = r3;

    reg lk = 1'b0;
    initial begin #2000; lk = 1'b1; end   // 2 us acquisition
    assign locked = lk;
endmodule
