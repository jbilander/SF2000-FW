#!/bin/bash
#==============================================================================
# sweep_opt.sh -- try Quartus optimization settings at a FIXED seed
#==============================================================================
#
# WHY THIS EXISTS
#
# sweep_seed.sh reshuffles placement. This reshuffles the netlist and the
# Fitter's effort level. They are orthogonal handles and this one has never
# been touched on this project: main_top.qsf carries FITTER_EFFORT
# "STANDARD FIT" and nothing else, so OPTIMIZATION_MODE is at its default
# "Balanced" and OPTIMIZATION_TECHNIQUE is at whatever the family default is.
#
# With MapROM wired in, 48 seeds gave a best of -0.011 ns at seed 28 (TNS
# -0.011, so ONE violated endpoint by 11 ps). That is 0.19% of the 5.820 ns
# period. Settings that move fMAX by a per cent are enough.
#
# ORDER MATTERS, AND THIS SCRIPT DEPENDS ON IT
#
# Hold the seed fixed while comparing settings, then re-sweep seeds on the
# winner. Doing it the other way round compares two things at once. Seed 28
# was found for the CURRENT netlist; any setting here that touches synthesis
# produces a different netlist, so 28 stops being special and the seed sweep
# has to be re-run afterwards. That re-sweep is the point -- the best seed on
# a better netlist is what finally closes it, if anything does.
#
# WHICH SETTINGS ARE REAL
#
# Checked against the Quartus Prime STANDARD Edition Settings File Reference
# (this is 23.1std, and Lite is a subset of Standard, not of Pro):
#
#   OPTIMIZATION_MODE            Standard values are Balanced (default),
#                                "High Performance Effort", "Aggressive
#                                Performance", "High Power Effort",
#                                "Aggressive Power". Supported on any Altera
#                                family, so MAX 10 included. Note the Pro
#                                Edition names ("Superior Performance",
#                                "... with Maximum Placement Effort") do NOT
#                                exist here -- do not copy them from the Pro
#                                docs, Quartus will reject them.
#   OPTIMIZATION_TECHNIQUE       AREA | SPEED | BALANCED. Synthesis.
#   PLACEMENT_EFFORT_MULTIPLIER  Default 1.0. Pro Edition refuses values
#                                above 1.0; STANDARD does not, which is why
#                                this is worth trying here and would not be
#                                on a Pro-only part.
#   FINAL_PLACEMENT_OPTIMIZATION AUTOMATICALLY (default) | ALWAYS | NEVER.
#   PHYSICAL_SYNTHESIS_*         Standard-Edition options. The docs mark them
#                                "no Arria 10 support", which implies MAX 10
#                                IS supported -- but a previous full compile
#                                printed Info (14896), "Fitter has disabled
#                                Advanced Physical Optimization because it is
#                                not supported for the current family". Those
#                                may or may not be the same mechanism. This
#                                script GREPS FOR 14896 and reports it per
#                                trial, so the question gets answered with
#                                evidence instead of being argued about.
#                                Register RETIMING is a documented Lite
#                                omission, so it is deliberately not tried.
#
# Anything Quartus does not recognise shows up as a warning in the log; the
# IGN column reports that too. A setting that was ignored but whose row moved
# means the row moved for some other reason -- re-run it before believing it.
#
# USAGE
#     ./sweep_opt.sh [seed]        # default 28
#
# ~1.5 min per trial (full synthesis each time, unlike the seed sweep).
#==============================================================================

set -u

PROJECT=SF2000
REVISION=main_top
QSF="${REVISION}.qsf"
SEED="${1:-28}"
BACKUP="${QSF}.preopt"
RESULTS=$(mktemp)
PINS_EXPECTED="${PINS_EXPECTED:-160}"

#------------------------------------------------------------------ guards ---
# Same guard as sweep_seed.sh, and for the same reason: a GUI device change
# silently deleted every set_location_assignment once, and the build that
# followed auto-placed 116 of 116 pins and reported timing that meant nothing.
PIN_COUNT=$(grep -c '^set_location_assignment' "$QSF" 2>/dev/null || echo 0)
if [ "$PIN_COUNT" -lt "$PINS_EXPECTED" ]; then
    echo "ERROR: $QSF has only $PIN_COUNT pin location assignments"
    echo "       (expected at least $PINS_EXPECTED). A GUI device change"
    echo "       deletes these. Recover with:"
    echo "           git checkout $QSF"
    echo "       then re-apply the device and junction temperatures BY HAND"
    echo "       (editing the file, not through the device dialog)."
    exit 1
fi
echo "Pin assignments: $PIN_COUNT (expected at least $PINS_EXPECTED)"

QUARTUS_BIN="${QUARTUS_BIN:-}"
if [ -z "$QUARTUS_BIN" ]; then
    for d in "$HOME"/intelFPGA_lite/*/quartus/bin /opt/intelFPGA_lite/*/quartus/bin; do
        if [ -x "$d/quartus_map" ]; then QUARTUS_BIN="$d"; break; fi
    done
fi
if [ -z "$QUARTUS_BIN" ] && command -v quartus_map > /dev/null 2>&1; then
    QUARTUS_BIN=$(dirname "$(command -v quartus_map)")
fi
if [ -z "$QUARTUS_BIN" ] || [ ! -x "$QUARTUS_BIN/quartus_map" ]; then
    echo "ERROR: cannot find quartus_map. Set QUARTUS_BIN explicitly."
    exit 1
fi
echo "Quartus binaries: $QUARTUS_BIN"

cp "$QSF" "$BACKUP"
echo "Backed up $QSF -> $BACKUP"
echo "Holding SEED at $SEED for every trial."
echo

#------------------------------------------------------------------ trials ---
# Each entry: label | one or more assignments, semicolon-separated.
# "-" means add nothing, i.e. the current file as the control.
TRIALS=(
  "baseline            | -"
  "mode=HighPerf       | OPTIMIZATION_MODE \"High Performance Effort\""
  "mode=AggrPerf       | OPTIMIZATION_MODE \"Aggressive Performance\""
  "tech=SPEED          | OPTIMIZATION_TECHNIQUE SPEED"
  "tech+AggrPerf       | OPTIMIZATION_TECHNIQUE SPEED;OPTIMIZATION_MODE \"Aggressive Performance\""
  "physsyn             | PHYSICAL_SYNTHESIS_COMBO_LOGIC ON;PHYSICAL_SYNTHESIS_REGISTER_DUPLICATION ON"
  "placement           | FINAL_PLACEMENT_OPTIMIZATION ALWAYS;PLACEMENT_EFFORT_MULTIPLIER 4.0;ROUTER_EFFORT_MULTIPLIER 4.0"
  "everything          | OPTIMIZATION_TECHNIQUE SPEED;OPTIMIZATION_MODE \"Aggressive Performance\";PHYSICAL_SYNTHESIS_COMBO_LOGIC ON;PHYSICAL_SYNTHESIS_REGISTER_DUPLICATION ON;FINAL_PLACEMENT_OPTIMIZATION ALWAYS;PLACEMENT_EFFORT_MULTIPLIER 4.0"
)

# Every name this script writes, so each trial starts from the same state
# rather than inheriting the previous one.
MANAGED='OPTIMIZATION_MODE|OPTIMIZATION_TECHNIQUE|PHYSICAL_SYNTHESIS_COMBO_LOGIC|PHYSICAL_SYNTHESIS_REGISTER_DUPLICATION|FINAL_PLACEMENT_OPTIMIZATION|PLACEMENT_EFFORT_MULTIPLIER|ROUTER_EFFORT_MULTIPLIER'

HEADER_DONE=""
HOT_LABEL=""
# Filled by the baseline trial, which MUST be first in TRIALS: every other
# row's IGN column is reported relative to it.
BASE_SIGS=""

for trial in "${TRIALS[@]}"; do
    LABEL="${trial%%|*}";  LABEL="${LABEL%"${LABEL##*[![:space:]]}"}"
    ASSIGNS="${trial#*|}"; ASSIGNS="${ASSIGNS#"${ASSIGNS%%[![:space:]]*}"}"
    LOG="/tmp/optsweep_${LABEL// /_}.log"
    : > "$LOG"

    # Rebuild the qsf from the backup every time, so trials cannot compound.
    cp "$BACKUP" "$QSF"
    sed -i -E "/^set_global_assignment -name ($MANAGED) /d" "$QSF"
    sed -i '/^set_global_assignment -name SEED /d' "$QSF"
    {
        echo ""
        echo "# --- sweep_opt.sh trial: $LABEL ---"
        echo "set_global_assignment -name SEED $SEED"
        if [ "$ASSIGNS" != "-" ]; then
            IFS=';' read -ra PARTS <<< "$ASSIGNS"
            for p in "${PARTS[@]}"; do
                echo "set_global_assignment -name $p"
            done
        fi
    } >> "$QSF"

    if ! "$QUARTUS_BIN/quartus_map" --read_settings_files=on \
          --write_settings_files=off "$PROJECT" -c "$REVISION" >> "$LOG" 2>&1; then
        printf '%-20s %12s %12s %12s %10s %s\n' "$LABEL" MAPFAIL - - - "see $LOG"
        continue
    fi
    if ! "$QUARTUS_BIN/quartus_fit" --read_settings_files=on \
          --write_settings_files=off "$PROJECT" -c "$REVISION" >> "$LOG" 2>&1; then
        printf '%-20s %12s %12s %12s %10s %s\n' "$LABEL" FITFAIL - - - "see $LOG"
        continue
    fi

    # The pinout guard again, mid-sweep: 169085 means the Fitter placed pins
    # itself and every number below it is fiction.
    if grep -q '169085' "$LOG"; then
        echo "ABORT: trial $LABEL hit Critical Warning 169085 (no exact pin"
        echo "       location assignments). The pinout was lost. Restoring $QSF."
        cp "$BACKUP" "$QSF"
        exit 1
    fi

    "$QUARTUS_BIN/quartus_sta" "$PROJECT" -c "$REVISION" >> "$LOG" 2>&1

    # Parsing lifted verbatim from sweep_seed.sh: label, slack and TNS in one
    # pass, keyed off the corner header rather than a temperature string.
    mapfile -t ROWS < <(awk '
        /Analyzing (Slow|Fast) [0-9]+mV -?[0-9]+C Model/ {
            match($0, /(Slow|Fast) [0-9]+mV -?[0-9]+C/)
            lbl = substr($0, RSTART, RLENGTH)
            gsub(/ [0-9]+mV /, "", lbl)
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

    # IGN: did Quartus ignore anything THIS TRIAL asked for?
    #
    # The first version of this reported matches absolutely, and printed
    # "14896 unrec" on every row INCLUDING baseline -- which adds nothing but
    # a SEED line. Both patterns fire on a plain compile: Info (14896)
    # ("Advanced Physical Optimization is not supported for the current
    # family") is unconditional on MAX 10, and the 'unrec' regex matches some
    # benign message in every log. A column that reads the same whatever you
    # do carries no information, and this one looked like a finding.
    #
    # So: capture baseline's warning set, and report only what is NEW relative
    # to it. Baseline itself always prints "-" by construction, which is the
    # self-check -- if baseline ever shows anything, this logic is wrong again.
    SIGS=$(grep -oiE 'Warning \([0-9]+\)|Info \(14896\)|assignment[^.]*(ignored|is not a valid)' \
           "$LOG" 2>/dev/null | sort -u)
    if [ "$LABEL" = "baseline" ]; then
        BASE_SIGS="$SIGS"
        IGN="-"
    else
        IGN=$(comm -13 <(echo "$BASE_SIGS") <(echo "$SIGS") | tr '\n' ' ')
        [ -z "${IGN// /}" ] && IGN="-"
    fi

    if [ -z "$HEADER_DONE" ]; then
        printf '%-20s %12s %12s %12s %10s %s\n' \
               trial "${LBL[0]:-corner1}" "${LBL[1]:-corner2}" "${LBL[2]:-corner3}" \
               "TNS ${LBL[0]:-}" "IGN"
        printf '%-20s %12s %12s %12s %10s %s\n' \
               -------------------- ------------ ------------ ------------ ---------- ---
        HEADER_DONE=1
        HOT_LABEL="${LBL[0]:-unknown corner}"
    fi

    printf '%-20s %12s %12s %12s %10s %s\n' "$LABEL" \
           "${SLK[0]:-?}" "${SLK[1]:-?}" "${SLK[2]:-?}" "${TNS[0]:-?}" "$IGN"
    echo "${SLK[0]:-?} $LABEL" >> "$RESULTS"
done

echo
echo "TNS = sum of negative slacks. 0.000 with positive slack means NO violated paths."
echo "IGN = Quartus said it ignored something. A row that moved while IGN is set"
echo "      moved for some OTHER reason -- re-run before believing it."

BEST=$(grep -v '^?' "$RESULTS" | sort -g -r | head -1)
if [ -n "$BEST" ]; then
    echo
    echo "Best: ${BEST#* } at ${BEST%% *} ns (${HOT_LABEL:-hot corner})"
fi

# Leave the file exactly as it was found. The winner is applied by hand,
# because the next step is NOT a compile -- it is re-running sweep_seed.sh on
# the new netlist, and that script manages SEED itself.
cp "$BACKUP" "$QSF"
rm -f "$RESULTS"
echo
echo "$QSF restored to its original state (backup kept at $BACKUP)."
echo "To adopt a winner, add its assignments to $QSF by hand, then run:"
echo "    ./sweep_seed.sh 1 48"
echo "because a new netlist needs a new seed."
