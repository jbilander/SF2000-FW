#!/bin/bash
#==============================================================================
# sweep_seed.sh -- find a Fitter placement seed that closes the last ~100 ps
#==============================================================================
#
# WHY THIS EXISTS
#
# At 171.818 MHz (5.820 ns) on a 10M04SCU324C8G the clk_sys domain's worst
# path was, at the -0.108 build:
#
#     hit|q -> Selector3~0 -> ras_timer[3][1]~0 -> ~4 -> ~19 -> ~20 -> reg
#     data path 5.802 ns, of which 4.155 ns (72%) is ROUTING,
#     placed across X10_Y6, X9_Y6, X10_Y4, X11_Y7, X6_Y7
#
# while the Fitter reported
#
#     "Router estimated average interconnect usage is 1% of the
#      available device resources"
#
# A 1.258 ns hop on a die at 1% interconnect usage is not congestion. It is
# the placer having no pressure to cluster a 5-LUT chain, so it doesn't. A
# different seed reshuffles placement and typically moves the critical path
# by 5-15% on a design this sparse -- far more than the ~100 ps wanted.
#
# This is also why six successive RTL changes each moved the violation to a
# new endpoint rather than removing it: the depth was never the binding
# constraint once it got under about 6 LUT levels.
#
# WHAT IT DOES
#
# Synthesises once, then for each seed re-runs ONLY the Fitter and the
# Timing Analyzer (seed affects placement, not synthesis), and records the
# worst setup slack at all three corners. ~11 s per seed.
#
# USAGE
#     cd ~/Projects/SF2000-FW
#     ./sweep_seed.sh                 # seeds 1..16
#     ./sweep_seed.sh 1 32            # seeds 1..32
#
# Quartus Prime Lite does not put its binaries on PATH, so this script
# finds them itself. To point it somewhere specific:
#
#     QUARTUS_BIN=~/intelFPGA_lite/23.1std/quartus/bin ./sweep_seed.sh
#
# The .qsf is restored to its original contents at the end, with the best
# seed appended as a single documented line. Nothing else is modified.
#==============================================================================

set -u

PROJECT=SF2000
REVISION=main_top
QSF="${REVISION}.qsf"
FIRST="${1:-1}"
LAST="${2:-16}"

[ -f "$QSF" ] || { echo "ERROR: $QSF not found -- run this from the project root."; exit 1; }

#------------------------------------------------------------------------------
# Locate the Quartus binaries.
#------------------------------------------------------------------------------
QUARTUS_BIN="${QUARTUS_BIN:-}"
if [ -z "$QUARTUS_BIN" ]; then
    for d in "$HOME"/intelFPGA_lite/*/quartus/bin \
             "$HOME"/intelFPGA/*/quartus/bin \
             /opt/intelFPGA_lite/*/quartus/bin \
             /opt/intelFPGA/*/quartus/bin \
             /opt/altera/*/quartus/bin; do
        if [ -x "$d/quartus_map" ]; then QUARTUS_BIN="$d"; break; fi
    done
fi
# If someone does have them on PATH, honour that.
if [ -z "$QUARTUS_BIN" ] && command -v quartus_map > /dev/null 2>&1; then
    QUARTUS_BIN=$(dirname "$(command -v quartus_map)")
fi
if [ -z "$QUARTUS_BIN" ] || [ ! -x "$QUARTUS_BIN/quartus_map" ]; then
    echo "ERROR: cannot find quartus_map. Set QUARTUS_BIN explicitly, e.g."
    echo "    QUARTUS_BIN=\$HOME/intelFPGA_lite/23.1std/quartus/bin ./sweep_seed.sh"
    exit 1
fi
echo "Quartus binaries: $QUARTUS_BIN"

BACKUP="${QSF}.preseed"
cp "$QSF" "$BACKUP"
echo "Backed up $QSF -> $BACKUP"

RESULTS=$(mktemp)
trap 'cp "$BACKUP" "$QSF"; rm -f "$RESULTS"' EXIT

# Strip any SEED line already present, so the sweep starts from a known state.
sed -i '/^set_global_assignment -name SEED /d' "$QSF"
CLEAN=$(mktemp); cp "$QSF" "$CLEAN"

echo
echo "Synthesising once (seed does not affect synthesis)..."
"$QUARTUS_BIN/quartus_map" --read_settings_files=on --write_settings_files=off \
            "$PROJECT" -c "$REVISION" > /tmp/seedsweep_map.log 2>&1 \
  || { echo "ERROR: quartus_map failed, see /tmp/seedsweep_map.log"; exit 1; }
echo "  ok"
echo

printf '%-6s %10s %10s %10s %10s\n' seed "slow85C" "slow0C" "fast0C" "TNS85C"
printf '%-6s %10s %10s %10s %10s\n' ------ ---------- ---------- ---------- ----------

for seed in $(seq "$FIRST" "$LAST"); do
    cp "$CLEAN" "$QSF"
    {
        echo ""
        echo "# Placement seed -- see sweep_seed.sh"
        echo "set_global_assignment -name SEED $seed"
    } >> "$QSF"

    LOG=/tmp/seedsweep_${seed}.log
    if ! "$QUARTUS_BIN/quartus_fit" --read_settings_files=on --write_settings_files=off \
                     "$PROJECT" -c "$REVISION" > "$LOG" 2>&1; then
        printf '%-6s %10s  (fitter failed, see %s)\n' "$seed" "FAIL" "$LOG"
        continue
    fi
    "$QUARTUS_BIN/quartus_sta" "$PROJECT" -c "$REVISION" >> "$LOG" 2>&1

    # Three corners are analysed in order: Slow 85C, Slow 0C, Fast 0C.
    mapfile -t SLACKS < <(grep 'Worst-case setup slack is' "$LOG" | awk '{print $NF}')
    S85="${SLACKS[0]:-?}"; S0="${SLACKS[1]:-?}"; F0="${SLACKS[2]:-?}"

    # TNS for the worst clock at the hot corner: first data row of the first
    # slack table, whose second field is the total negative slack.
    TNS=$(awk '/Analyzing Slow 1200mV 85C Model/{c=1}
               c && /Info \(332119\):  *-?[0-9]/{print $4; exit}' "$LOG")

    printf '%-6s %10s %10s %10s %10s\n' "$seed" "$S85" "$S0" "$F0" "${TNS:-0.000}"
    echo "$S85 $seed" >> "$RESULTS"
done

echo
BEST=$(sort -g -r "$RESULTS" | head -1)
BEST_SLACK=$(echo "$BEST" | cut -d' ' -f1)
BEST_SEED=$(echo "$BEST" | cut -d' ' -f2)

echo "Best: seed $BEST_SEED at $BEST_SLACK ns (Slow 85C)"
echo

cp "$CLEAN" "$QSF"
{
    echo ""
    echo "#------------------------------------------------------------------"
    echo "# PLACEMENT SEED"
    echo "#"
    echo "# Found by sweep_seed.sh over seeds ${FIRST}..${LAST}."
    echo "# Slow 1200mV 85C worst setup slack: ${BEST_SLACK} ns"
    echo "#"
    echo "# The clk_sys critical path is ~72% routing on a die at 1%"
    echo "# interconnect usage, so placement choice is worth more than"
    echo "# another level of logic. Re-sweep after any change that moves"
    echo "# the critical path -- a seed is specific to a netlist, and"
    echo "# deleting sdram_bist.v will invalidate this one."
    echo "#------------------------------------------------------------------"
    echo "set_global_assignment -name SEED $BEST_SEED"
} >> "$QSF"
cp "$QSF" "${QSF}.bestseed"
trap 'rm -f "$RESULTS"' EXIT

echo "Wrote seed $BEST_SEED into $QSF (original kept as $BACKUP)."
echo
echo "Now run a full compile, then the split timing reports:"
echo
echo "    $QUARTUS_BIN/quartus_sh --flow compile $PROJECT -c $REVISION"
echo "    $QUARTUS_BIN/quartus_sta -t timing_split.tcl"
echo
