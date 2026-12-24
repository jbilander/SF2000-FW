#!/bin/bash
# SF2000 rev 3A SDRAM controller regression.
#
# Sweeps the two line standards, both memory densities the rev 3A footprint
# accepts, and both speed grades the BOM might ship, against the
# timing-enforcing model. Any timing violation or data mismatch fails the run.
set -u
cd "$(dirname "$0")/.."
SRC="sim/tb_sdram_sf2000.v rtl/sdram_ctrl.v sim/sdram_model_checked.v"
OUT=${OUT:-/tmp/sf2000_sdram}
fail=0
for grid in PAL NTSC; do
  for den in ROW13 ROW12; do
    for grade in GRADE6 GRADE7; do
      defs=""
      [ "$grid"  = NTSC   ] && defs="$defs -DNTSC"
      [ "$den"   = ROW12  ] && defs="$defs -DROW12"
      [ "$grade" = GRADE7 ] && defs="$defs -DGRADE7"
      tag="${grid}_${den}_${grade}"
      mkdir -p "$OUT/$tag"
      if ! verilator-cli --binary -j 2 -Wno-fatal --top-module tb_sdram_sf2000 \
           --Mdir "$OUT/$tag" -o "tb_$tag" $defs $SRC > "$OUT/$tag/build.log" 2>&1; then
        echo "BUILD FAIL  $tag"; fail=1; continue
      fi
      log="$OUT/$tag/run.log"
      timeout 600 "$OUT/$tag/tb_$tag" > "$log" 2>&1
      nf=$(grep -c '  FAIL' "$log")
      nv=$(grep -oE '[0-9]+ TIMING VIOLATIONS' "$log" | grep -oE '^[0-9]+')
      hit=$(grep -E '^    HIT' "$log" | awk '{print $4, $5, $6, $7, $8}')
      verdict=$(grep -A1 'DTACK verdict' "$log" | tail -1 | sed 's/.*-> //')
      if grep -q 'ALL PASS' "$log" && [ "$nf" = 0 ] && [ "${nv:-1}" = 0 ]; then
        printf 'PASS  %-22s hit %-26s %s\n' "$tag" "$hit" "$verdict"
      else
        printf 'FAIL  %-22s %s failures, %s violations\n' "$tag" "$nf" "${nv:-?}"; fail=1
      fi
    done
  done
done
echo
[ $fail = 0 ] && echo "== SDRAM regression: ALL CONFIGURATIONS PASS ==" \
              || echo "== SDRAM regression: FAILURES ABOVE =="
exit $fail
