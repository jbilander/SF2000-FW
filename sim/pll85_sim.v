`timescale 1ns/1ps
// Simulation-only stand-in for the Quartus ALTPLL instance. Free-running at the
// PAL grid rate; it does not track inclk0, which is fine because grid_locked
// gates only the LED and not the SDRAM path.
//
// The one thing this stub does have to get right is the PHASE between c0 and
// c2, because that is what tb_main_top is checking end to end. On the real part
// c0 carries a +218.57 degree shift and feeds CLK_SDRAM; c2 is the internal
// clock at zero phase. Get the sign wrong here and reads come back as garbage
// or the model's tIS check fires -- which is the point of modelling it at all.
module pll85 (
    input  areset,
    input  inclk0,
    output c0,          // 85 MHz at +218.57 deg, out to the SDRAM
    output c1,          // 42 MHz
    output c2,          // 85 MHz at 0 deg, internal
    output locked
);
    localparam real HALF   =  5.873665;                 // 85.125480 MHz, PAL
    localparam real PERIOD = 11.747330;
    localparam real SHIFT  = PERIOD * 218.57 / 360.0;   // 7.131968 ns at PAL

    reg r0 = 1'b0, r1 = 1'b0, r2 = 1'b0;

    always #(HALF)   r2 = ~r2;      // rises at HALF, HALF+PERIOD, ...
    always #(PERIOD) r1 = ~r1;      // 42.562740 MHz

    initial begin
        #(SHIFT);
        forever #(HALF) r0 = ~r0;   // rises at SHIFT+HALF, i.e. SHIFT after c2
    end

    assign c0 = r0;
    assign c1 = r1;
    assign c2 = r2;

    reg lk = 1'b0;
    initial begin #2000; lk = 1'b1; end   // 2 us acquisition
    assign locked = lk;
endmodule
