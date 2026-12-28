#!/usr/bin/env python3
"""
gen_pincheck.py -- generate the pin-validation revision for SF2000 rev 3A.

WHY THIS EXISTS

main_top.qsf assigns 160 pins. The SDRAM bring-up top level declares 48 of
them, so every Fitter run so far has emitted

    Warning (15706): Node "<name>" is assigned to location or region,
                     but does not exist in design

for the other 112 and placed nothing. Those 112 assignments have therefore
never been checked by a fit: not for pin legality, not for I/O standard
support on that ball, not for bank VCCIO consistency, not for collision
with a configuration or JTAG pin. The rev 3A board is about to be fabbed
with those assignments baked into copper.

This generates a throwaway top level that declares all 160 and keeps every
one of them alive, so the Fitter has to place and check the lot.

ON PIN DIRECTIONS

Directions are taken from the reference design on origin/main where that
design has the signal, and are a best reading of the schematic elsewhere.
They do NOT need reviewing for this build's purpose: pin legality, I/O
standard support, bank VCCIO and config-pin collision are all direction-
independent on MAX 10 GPIO. Getting one wrong costs nothing here. It would
matter in main_top.v; it does not matter in main_top_pincheck.v.

WHAT THIS IS NOT

Not a bitstream to program. The logic is a shift register with no function.
The logic cell count it reports is meaningless -- use measure_modules.sh for
resources. This build answers exactly one question: are the pin assignments
legal?

USAGE
    python3 tools/gen_pincheck.py          # from the project root
    quartus_sh --flow compile SF2000 -c pincheck
"""

import io
import os
import re
import sys

QSF = "main_top.qsf"
TOP = "rtl/main_top.v"
OUT_V = "rtl/main_top_pincheck.v"
OUT_QSF = "pincheck.qsf"
OUT_SDC = "pincheck.sdc"

# NTSC colour clock, the real C7M. Nothing here depends on the value: it
# exists only so the Timing Analyzer has a base clock. Without an SDC
# Quartus calls derive_clocks -period 1.0, invents a 1 GHz clock on
# C7M_3V3, and reports the keep-alive shift register failing against it --
# two Critical Warnings and three "timing requirements not met" lines that
# mean nothing and that every future reader would have to learn to ignore.
C7M_PERIOD_NS = 139.683

# Directions for pins the SDRAM top level does not declare. Sources:
#   ref   = origin/main reference design has this signal
#   r3A   = new on rev 3A, read from the net name and 68000/Zorro convention
DIRS = {
    # --- 68000 bus, from the reference design -----------------------------
    "RW_3V3": "input", "UDS_3V3": "input", "LDS_3V3": "input",
    "AS_CPU_3V3": "input", "VPA_3V3": "input",
    "FC0_3V3": "input", "FC1_3V3": "input", "FC2_3V3": "input",
    "DTACK_MB_3V3": "input", "BGACK_3V3": "input", "BG_CPU_3V3": "input",
    "CFGIN_3V3": "input", "RST_3V3": "input", "CLK7M_3V3": "input",
    "VMA_3V3": "output", "DTACK_CPU_3V3": "output",
    "BR_CPU_3V3": "output", "CFGOUT_3V3": "output", "INT2_3V3": "output",
    "AS_MB_3V3": "inout", "BR_3V3": "inout", "BG_3V3": "inout",
    "E_3V3": "inout",
    # --- new on rev 3A ----------------------------------------------------
    "OSC_CLK": "input", "CDAC_3V3": "input",
    "BERR_3V3": "inout", "HLT_3V3": "inout", "XRDY_3V3": "inout",
    "AVEC": "output", "BOSS_3V3": "output", "OVR_3V3": "output",
    "INT6_3V3": "output",
    "IPL0_3V3": "output", "IPL1_3V3": "output", "IPL2_3V3": "output",
    # --- straps -----------------------------------------------------------
    "RAMSZ0": "input", "RAMSZ1": "input", "RAMSZ2": "input",
    "RAMSZ3": "input", "JP1": "input", "JP2": "input", "JP3": "input",
    "PROG_DET": "input",
    # --- SD card ----------------------------------------------------------
    "SD_MISO": "input", "SD_CD": "input",
    "SD_MOSI": "output", "SD_CLK": "output",
    "SD_D1": "inout", "SD_D2": "inout",
    # --- SPI to RP2354 and W25Q16 ----------------------------------------
    "MISO": "input", "IRQ_RP2354": "input",
    "MOSI": "output", "SCLK": "output",
    "SS_RP2354": "output", "SS_W25Q16": "output",
    # --- clockport --------------------------------------------------------
    "CP_INT6_3V3": "input",
    "CP_CS_3V3": "output", "CP_IORD_3V3": "output",
    "CP_IOWR_3V3": "output", "CP_RTC_CS_3V3": "output",
}
for i in range(2, 6):
    DIRS["CP_A%d_3V3" % i] = "output"
for i in range(8):
    DIRS["CP_D%d_3V3" % i] = "inout"
for i in range(16):
    DIRS["D%d_3V3" % i] = "inout"
for i in range(24):
    DIRS["A%d_3V3" % i] = "input"

CLOCK = "C7M_3V3"


def die(msg):
    sys.stderr.write("ERROR: %s\n" % msg)
    sys.exit(1)


def read(path):
    with io.open(path, encoding="utf-8") as f:
        return f.read()


def main():
    for p in (QSF, TOP):
        if not os.path.exists(p):
            die("%s not found -- run this from the project root." % p)

    qsf = read(QSF)
    pins = sorted(set(re.findall(
        r"^set_location_assignment\s+PIN_\S+\s+-to\s+(\S+)", qsf, re.M)))
    if not pins:
        die("no location assignments found in %s" % QSF)

    # Directions already declared by the real top level are authoritative.
    top = read(TOP)
    head = top[top.index("module main_top"):]
    head = head[:head.index(");")]
    known = {}
    for d, name in re.findall(
            r"^\s*(input|output|inout)\s+(?:wire|reg)?\s*(?:\[[^\]]*\]\s*)?"
            r"(\w+)", head, re.M):
        known[name] = d

    missing = [p for p in pins if p not in known and p not in DIRS]
    if missing:
        die("no direction for: %s\n       add them to DIRS in this script."
            % ", ".join(missing))

    direction = {p: known.get(p, DIRS.get(p)) for p in pins}
    if CLOCK not in direction:
        die("%s is not among the assigned pins" % CLOCK)

    ins = [p for p in pins if direction[p] == "input" and p != CLOCK]
    outs = [p for p in pins if direction[p] == "output"]
    bidis = [p for p in pins if direction[p] == "inout"]

    # ---- Verilog ---------------------------------------------------------
    w = []
    w.append("// " + "=" * 74)
    w.append("// main_top_pincheck.v -- GENERATED by tools/gen_pincheck.py")
    w.append("// Do not edit. Re-run the generator after changing main_top.qsf.")
    w.append("//")
    w.append("// Declares all %d assigned pins so the Fitter must place and"
             % len(pins))
    w.append("// check every one. NOT a bitstream to program: the logic is a")
    w.append("// shift register with no function, and its resource count means")
    w.append("// nothing. This build answers one question -- are the pin")
    w.append("// assignments legal on a 10M04SCU324C8G?")
    w.append("//")
    w.append("//   inputs  %3d     outputs %3d     bidirectional %3d"
             % (len(ins) + 1, len(outs), len(bidis)))
    w.append("// " + "=" * 74)
    w.append("")
    w.append("module main_top_pincheck (")
    decl = (["    input  wire %s" % CLOCK]
            + ["    input  wire %s" % p for p in ins]
            + ["    output wire %s" % p for p in outs]
            + ["    inout  wire %s" % p for p in bidis])
    w.append(",\n".join(decl))
    w.append(");")
    w.append("")
    w.append("    // Fold every input into one term so none can be stripped.")
    w.append("    wire gather = ^{")
    terms = ins + bidis
    for i in range(0, len(terms), 4):
        row = ", ".join(terms[i:i + 4])
        w.append("        %s%s" % (row, "," if i + 4 < len(terms) else ""))
    w.append("    };")
    w.append("")
    w.append("    // ...and spread it back out, so no output is a constant")
    w.append("    // and the Fitter cannot fold the I/O ring away.")
    w.append("    reg [%d:0] chain = %d'd0;" % (len(pins) - 1, len(pins)))
    w.append("    always @(posedge %s)" % CLOCK)
    w.append("        chain <= {chain[%d:0], gather};" % (len(pins) - 2))
    w.append("")
    for i, p in enumerate(outs):
        w.append("    assign %-16s = chain[%d];" % (p, i))
    w.append("")
    base = len(outs)
    for i, p in enumerate(bidis):
        w.append("    assign %-16s = chain[%d] ? chain[%d] : 1'bz;"
                 % (p, base + i, base + i + 1))
    w.append("")
    w.append("endmodule")
    w.append("")
    with io.open(OUT_V, "w", encoding="utf-8") as f:
        f.write("\n".join(w))

    # ---- revision .qsf ---------------------------------------------------
    # Keep every pin, I/O standard and device assignment; swap the top level
    # and the source list. No SDC: this build is not a timing run.
    out = []
    for line in qsf.splitlines():
        s = line.strip()
        if re.match(r"set_global_assignment\s+-name\s+"
                    r"(VERILOG_FILE|QIP_FILE|SDC_FILE|SEED)\b", s):
            continue
        if re.match(r"set_instance_assignment\s+-name\s+"
                    r"FAST_(INPUT|OUTPUT|OUTPUT_ENABLE)_REGISTER\b", s):
            continue   # name nets of the real design; noise here
        if "TOP_LEVEL_ENTITY" in s:
            out.append("set_global_assignment -name TOP_LEVEL_ENTITY "
                       "main_top_pincheck")
            continue
        out.append(line)
    out += [
        "",
        "# --- pin-validation revision ------------------------------------",
        "# Generated by tools/gen_pincheck.py. Same pins, same I/O standards,",
        "# same device as main_top; only the top level differs. No SDC file:",
        "# this run is about pin legality, not timing.",
        "set_global_assignment -name VERILOG_FILE rtl/main_top_pincheck.v",
        "set_global_assignment -name SDC_FILE pincheck.sdc",
        "",
    ]
    with io.open(OUT_QSF, "w", encoding="utf-8") as f:
        f.write("\n".join(out))

    with io.open(OUT_SDC, "w", encoding="utf-8") as f:
        f.write(
            "# GENERATED by tools/gen_pincheck.py -- do not edit.\n"
            "#\n"
            "# One clock, so the Timing Analyzer has a base clock and stops\n"
            "# inventing a 1 GHz one. The pin-validation build has no real\n"
            "# timing to check: its logic is a shift register that exists\n"
            "# only to stop the I/O ring being optimised away. Read the pin\n"
            "# placement from this run, not the slack.\n"
            "\n"
            "create_clock -period %.3f -name C7M_3V3 [get_ports %s]\n"
            "derive_clock_uncertainty\n" % (C7M_PERIOD_NS, CLOCK))

    print("%s   %d pins  (%d in, %d out, %d inout)"
          % (OUT_V, len(pins), len(ins) + 1, len(outs), len(bidis)))
    print("%s     revision ready" % OUT_QSF)
    print("%s     C7M at %.3f ns, so the timing section stays quiet"
          % (OUT_SDC, C7M_PERIOD_NS))
    print()
    print("  quartus_sh --flow compile SF2000 -c pincheck")


if __name__ == "__main__":
    main()
