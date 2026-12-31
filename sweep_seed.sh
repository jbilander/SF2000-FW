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
# Column titles come from the corners quartus_sta actually analysed, which
# depend on MIN_/MAX_CORE_JUNCTION_TEMP. Do not assume 85C/0C.
#
# WHAT 48 SEEDS SETTLED
#
# On the 10M04SCU324C8G at 0/85 with DMA in, seeds 1..48 gave a distribution
# centred near -0.53 ns with ONE outlier at -0.049 (seed 8) and nothing else
# past -0.2. No seed cleared. The lesson is the limit of this script: a seed
# sweep is worth trying when the deficit is inside the spread, but a thin
# upper tail across 48 samples means the part, not the placement, is short.
# The same netlist on a 10M04SCU324I7G at -40/100 passed on 8 of 16 seeds,
# best +0.362 at Slow 100C -- clearing by a third of a nanosecond while
# absorbing 15 C MORE derating than the C8 was ever asked to.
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
# PIN ASSIGNMENTS MUST SURVIVE THE SWEEP.
#
# On 30 Dec a device change through the Quartus GUI silently deleted every
# set_location_assignment from the .qsf. The sweep still ran, still reported
# plausible per-seed numbers, and the full compile that followed placed the
# 7 MHz clock input on K8 instead of K12 and scattered DQ9..DQ13 to the far
# side of the die. That bitstream could not have worked on the board, and
# nothing in this script said a word about it.
#
# The Fitter does say something -- Critical Warning 169085, "No exact pin
# location assignment(s) for N pins of N total pins" -- so the sweep now
# refuses to run rather than produce numbers for a pinout that is not the
# board's.
#------------------------------------------------------------------------------
PINS_EXPECTED="${PINS_EXPECTED:-160}"
PINS_FOUND=$(grep -c '^set_location_assignment' "$QSF" || true)
if [ "$PINS_FOUND" -lt "$PINS_EXPECTED" ]; then
    echo "ERROR: $QSF has $PINS_FOUND location assignments, expected $PINS_EXPECTED."
    echo "       The pinout has been lost -- restore it before sweeping:"
    echo "           git checkout $QSF"
    echo "       then re-apply DEVICE and the junction temperatures BY HAND."
    echo "       (Set PINS_EXPECTED=$PINS_FOUND to override if this is intended.)"
    exit 1
fi
echo "Pin assignments: $PINS_FOUND (expected at least $PINS_EXPECTED)"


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

# The header is printed inside the loop, from the corner names found in the
# first seed's log -- see the note on corner names below.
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
    # A fit that lost the pinout is not a data point, it is a trap: the
    # numbers look ordinary and the bitstream is unusable. Stop at the first
    # one rather than finishing the sweep and reporting a "best" seed.
    if grep -q '169085' "$LOG"; then
        echo ""
        echo "ERROR: seed $seed fitted with NO pin location assignments."
        echo "       $(grep -m1 '169085' "$LOG" | sed 's/^[[:space:]]*//')"
        echo "       The .qsf had $PINS_FOUND location assignments at the start of"
        echo "       this run, so they were dropped during it -- check whether"
        echo "       Quartus is open and rewriting the file."
        exit 1
    fi

    "$QUARTUS_BIN/quartus_sta" "$PROJECT" -c "$REVISION" >> "$LOG" 2>&1

    # CORNER NAMES ARE NOT HARDCODED, and must never be again. They are a
    # function of MIN_/MAX_CORE_JUNCTION_TEMP, not of the design: at 0/85 the
    # models are "Slow 1200mV 85C", "Slow 1200mV 0C", "Fast 1200mV 0C", and at
    # -40/100 every one of those names changes to 100C/-40C/-40C.
    #
    # The earlier version grepped literally for "Analyzing Slow 1200mV 85C
    # Model" to find the TNS table. On the 10M04SCU324I7G at -40/100 that
    # string does not occur, awk matched nothing, and `${TNS:-0.000}` filled
    # the column with 0.000 -- which is exactly the value a PASSING corner
    # reports. A whole 16-seed sweep came back reading as though every seed
    # had zero negative slack. The slack columns were positional so they
    # stayed correct, which made the bad column look all the more plausible.
    #
    # So: parse label, slack and TNS together, in one pass, keyed off the
    # corner header rather than any particular temperature, and pair them by
    # construction instead of by index.
    mapfile -t ROWS < <(awk '
        /Analyzing (Slow|Fast) [0-9]+mV -?[0-9]+C Model/ {
            match($0, /(Slow|Fast) [0-9]+mV -?[0-9]+C/)
            lbl = substr($0, RSTART, RLENGTH)
            gsub(/ [0-9]+mV /, "", lbl)        # "Slow 1200mV 100C" -> "Slow100C"
            corner = lbl; want_slack = 1; next
        }
        want_slack && /Worst-case setup slack is/ {
            slack = $NF; want_slack = 0; want_tns = 1; next
        }
        want_tns && /Info \(332119\): *-?[0-9]/ {
            print corner, slack, $4; want_tns = 0; next
        }' "$LOG")

    LBL=(); SLK=(); TNS=()
    for row in "${ROWS[@]}"; do
        read -r l s t <<< "$row"
        LBL+=("$l"); SLK+=("$s"); TNS+=("$t")
    done

    # Header is printed from the corners actually analysed, once we have seen
    # them, so the column titles can never drift from the data underneath.
    if [ -z "${HEADER_DONE:-}" ]; then
        printf '%-6s %12s %12s %12s %10s\n' \
               seed "${LBL[0]:-corner1}" "${LBL[1]:-corner2}" "${LBL[2]:-corner3}" \
               "TNS ${LBL[0]:-}"
        printf '%-6s %12s %12s %12s %10s\n' \
               ------ ------------ ------------ ------------ ----------
        HEADER_DONE=1
        HOT_LABEL="${LBL[0]:-unknown corner}"
    fi

    # A missing value prints as `?`, never as a number. `?` sorts away from
    # the winners and is visible; 0.000 is indistinguishable from success.
    printf '%-6s %12s %12s %12s %10s\n' "$seed" \
           "${SLK[0]:-?}" "${SLK[1]:-?}" "${SLK[2]:-?}" "${TNS[0]:-?}"
    echo "${SLK[0]:-?} $seed" >> "$RESULTS"
done

echo
# This column has been misread twice, once because it was broken and once
# because it was right. TNS is the SUM of negative slacks, so 0.000 against a
# positive worst slack is not a missing value -- it is the statement that no
# path is violated. A failing corner can never show 0.000, and |TNS| is always
# at least |worst slack|, because the worst path is one of the terms. A value
# this script could not extract prints as `?`, never as a number.
echo "TNS = sum of negative slacks. 0.000 with positive slack means NO violated paths."

BEST=$(sort -g -r "$RESULTS" | head -1)
BEST_SLACK=$(echo "$BEST" | cut -d' ' -f1)
BEST_SEED=$(echo "$BEST" | cut -d' ' -f2)

echo "Best: seed $BEST_SEED at $BEST_SLACK ns (${HOT_LABEL:-hot corner})"
echo

cp "$CLEAN" "$QSF"
{
    echo ""
    echo "#------------------------------------------------------------------"
    echo "# PLACEMENT SEED"
    echo "#"
    echo "# Found by sweep_seed.sh over seeds ${FIRST}..${LAST}."
    echo "# ${HOT_LABEL:-hot corner} worst setup slack: ${BEST_SLACK} ns"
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
