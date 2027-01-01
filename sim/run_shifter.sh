#!/bin/bash
# Build and run tb_shifter. With --mutants, re-run the four that are known to
# be caught -- a bench that has never failed proves nothing.
#
# Run from the repo root: the bench writes sim/w25q16_test.hex and reloads it
# with $readmemh, which resolves from the working directory.
set -u
cd "$(dirname "$0")/.." || exit 1
V="verilator-cli --binary -j 2 -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC"
SRC="sim/tb_shifter.v rtl/shifter.v sim/w25q16_model.v"

$V --top-module tb_shifter --Mdir /tmp/vsh -o shifter_tb $SRC > /tmp/vsh_build.log 2>&1 \
  || { echo "BUILD FAILED"; tail -20 /tmp/vsh_build.log; exit 1; }
/tmp/vsh/shifter_tb 2>&1 | grep -vE '^        03h|^        one extra|exceeds the 50 MHz'
[ "${1:-}" = "--mutants" ] || exit 0

echo; echo "Mutants (every one of these MUST fail):"
mut() {
  rm -rf /tmp/shmut; mkdir -p /tmp/shmut/rtl /tmp/shmut/sim
  cp rtl/shifter.v /tmp/shmut/rtl/; cp sim/w25q16_model.v /tmp/shmut/sim/
  python3 -I -c "
p='/tmp/shmut/$2'; s=open(p).read()
assert s.count('''$3''')==1, 'anchor matched %d times -- the file moved, fix this script' % s.count('''$3''')
open(p,'w').write(s.replace('''$3''','''$4'''))" || { printf '  %-32s ANCHOR MISS\n' "$1"; return; }
  if $V --top-module tb_shifter --Mdir /tmp/shmut/obj -o mt \
       sim/tb_shifter.v /tmp/shmut/rtl/shifter.v /tmp/shmut/sim/w25q16_model.v > /tmp/shmut/b.log 2>&1; then
    printf '  %-32s %s\n' "$1" "$(/tmp/shmut/obj/mt 2>&1 | grep -oE 'ALL PASS \([0-9]+ checks\)|=== [0-9]+ error\(s\) ===' | head -1)"
  else printf '  %-32s BUILD FAILED\n' "$1"; fi
}
mut "MISO shifted in LSB-first" "rtl/shifter.v" "sr <= {sr[6:0], MISO};" "sr <= {MISO, sr[7:1]};"
mut "sample on the low phase"   "rtl/shifter.v" "if (SCLK) begin
                        sr <= {sr[6:0], MISO};" "if (!SCLK) begin
                        sr <= {sr[6:0], MISO};"
mut "started fix reverted"      "sim/w25q16_model.v" "            if (!started) begin" "            if (1'b0) begin"
mut "fast-read dummy skipped"   "sim/w25q16_model.v" "cmd == CMD_FASTREAD && phase == 32'd4" "cmd == CMD_FASTREAD && phase == 32'd3"
