# ---------------------------------------------------------------------------
# SF2000.sdc -- timing constraints, Rev. 3A MAX 10, milestone 1
#
# Written fresh for Quartus. Do NOT reuse SF2000-FW.sdc from the Trion branch:
# both are Synopsys SDC, but that file's create_clock targets name Efinity's
# PLL and ports, so here it would either error or -- worse -- constrain nothing
# and let the Timing Analyzer report that everything passes.
# ---------------------------------------------------------------------------

# ---- Reference clock -------------------------------------------------------
# C7M is U17's reconstructed 7 MHz arriving on K12 through R2.
#
#   PAL    7.09379 MHz -> 140.968 ns
#   NTSC   7.15909 MHz -> 139.683 ns
#
# One bitstream serves both: the PLL multiplies whatever it is given, so the
# whole design runs 0.9 % faster on NTSC. Constrain at the NTSC period, which
# is the shorter of the two and therefore the one that has to close.
#
# The port is C7M_3V3, the KiCad net name. The clock is *named* C7M because
# that is what it is; only the -to target has to match the port.
#
# Set the ALTPLL wizard's inclk0 frequency to 7.15909 MHz as well. If the two
# disagree you get "PLL cross checking found inconsistent PLL clock settings"
# on every pass, which is noise that hides real warnings.
create_clock -name C7M -period 139.683 [get_ports {C7M_3V3}]

# Everything downstream comes from the PLL, so let the tool work the output
# clocks out rather than naming them here -- the names the wizard gives them
# are its business, not ours.
derive_pll_clocks
derive_clock_uncertainty

# ---- Static outputs --------------------------------------------------------
# The bus isolation controls are constants in this milestone. They become real
# timed signals when the bus logic arrives; until then they have no path worth
# analysing, and leaving them unconstrained produces noise in the report that
# hides anything that matters.
set_false_path -to [get_ports {OE_ABUS}]
set_false_path -to [get_ports {OE_D_HIGH}]
set_false_path -to [get_ports {OE_D_LOW}]
set_false_path -to [get_ports {DATA_DIR}]
set_false_path -to [get_ports {CP_BUF_OE}]
set_false_path -to [get_ports {CP_D_DIR}]
set_false_path -to [get_ports {CP_RESET}]

# An LED. It does not have a timing requirement.
set_false_path -to [get_ports {SD_CS}]

# ---- CLKCPU ----------------------------------------------------------------
# CLKCPU is a PLL output going straight to a pin and on to the 68SEC000. In
# this milestone nothing is timed against it, because no bus cycles run, so it
# is left unconstrained on purpose rather than constrained wrongly.
#
# When the bus logic lands this needs doing properly: a create_generated_clock
# on the port, sourced from the PLL output pin, and then set_output_delay on
# everything the CPU samples. Add that with the first cycle-generating commit,
# not before -- a guessed constraint is worse than none, because it reports
# green.
set_false_path -to [get_ports {CLKCPU}]
