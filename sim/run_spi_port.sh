#!/bin/bash
# Build and run tb_spi_port. With --mutants, re-run the four that are known to
# be caught. A bench that has never failed proves nothing.
#
# Run from the repo root: the bench writes sim/w25q16_test.hex and reloads it
# with $readmemh, which resolves from the working directory.
set -u
cd "$(dirname "$0")/.." || exit 1
V="verilator-cli --binary -j 2 -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC"
SRC="sim/tb_spi_port.v rtl/spi_port.v sim/w25q16_model.v"
FILTER='^        03h|^        one extra|exceeds the 50 MHz'

$V --top-module tb_spi_port --Mdir /tmp/vsp -o spi_tb $SRC > /tmp/vsp_build.log 2>&1 \
  || { echo "BUILD FAILED"; tail -20 /tmp/vsp_build.log; exit 1; }
/tmp/vsp/spi_tb 2>&1 | grep -vE "$FILTER"
[ "${1:-}" = "--mutants" ] || exit 0

echo; echo "Mutants (every one MUST fail):"
mut() {
  rm -rf /tmp/spmut; mkdir -p /tmp/spmut; cp rtl/spi_port.v /tmp/spmut/
  python3 -I -c "
p='/tmp/spmut/spi_port.v'; s=open(p).read()
assert s.count('''$2''')==1, 'anchor matched %d times -- the file moved, fix this script' % s.count('''$2''')
open(p,'w').write(s.replace('''$2''','''$3'''))" || { printf '  %-40s ANCHOR MISS\n' "$1"; return; }
  if $V --top-module tb_spi_port --Mdir /tmp/spmut/obj -o mt \
       sim/tb_spi_port.v /tmp/spmut/spi_port.v sim/w25q16_model.v > /tmp/spmut/b.log 2>&1; then
    printf '  %-40s %s\n' "$1" "$(/tmp/spmut/obj/mt 2>&1 | grep -oE 'ALL PASS \([0-9]+ checks\)|=== [0-9]+ error\(s\) ===' | head -1)"
  else printf '  %-40s BUILD FAILED\n' "$1"; fi
}
mut "SS_RP2354 tristated like the others" "assign ss_rp_n    = ~(sel_rp    & ~prog_active);" "assign ss_rp_n    = prog_active ? 1'bz : ~sel_rp;"
mut "transfers accepted while released"   "if (tx_start && !prog_active) begin" "if (tx_start) begin"
mut "MISO sampled on the low phase"       "if (sclk_r) begin
                            // End of the high phase: sample MISO, then drop" "if (!sclk_r) begin
                            // End of the high phase: sample MISO, then drop"
mut "shift direction reversed"            "sh <= {sh[6:0], miso};" "sh <= {miso, sh[7:1]};"
echo
echo "NOT tested, and cannot be: the two-flop synchroniser on PROG_DET."
echo "Replacing prog_s[1] with prog_det passes every check, because"
echo "metastability is not observable in a zero-delay simulation driven by a"
echo "clean bench signal. It is there because PROG_DET is a human pushing a"
echo "header onto pins, not because a test proves it."
