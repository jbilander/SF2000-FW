#!/bin/bash
# Build and run tb_rom_loader. With --mutants, re-run the six that are known
# to be caught. A bench that has never failed proves nothing.
set -u
cd "$(dirname "$0")/.." || exit 1
V="verilator-cli --binary -j 2 -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC"
SRC="sim/tb_rom_loader.v rtl/rom_loader.v rtl/spi_port.v sim/w25q16_model.v"

$V --top-module tb_rom_loader --Mdir /tmp/vrl -o rl_tb $SRC > /tmp/vrl_build.log 2>&1 \
  || { echo "BUILD FAILED"; tail -20 /tmp/vrl_build.log; exit 1; }
/tmp/vrl/rl_tb 2>&1 | grep -vE 'Verilator|S i m u l|\$finish'
[ "${1:-}" = "--mutants" ] || exit 0

echo; echo "Mutants (every one MUST fail):"
mut() {
  rm -rf /tmp/rlmut; mkdir -p /tmp/rlmut; cp rtl/rom_loader.v /tmp/rlmut/
  python3 -I -c "
p='/tmp/rlmut/rom_loader.v'; s=open(p).read()
assert s.count('''$2''')==1, 'anchor matched %d times -- the file moved, fix this script' % s.count('''$2''')
open(p,'w').write(s.replace('''$2''','''$3'''))" || { printf '  %-38s ANCHOR MISS\n' "$1"; return; }
  if $V --top-module tb_rom_loader --Mdir /tmp/rlmut/obj -o mt \
       sim/tb_rom_loader.v /tmp/rlmut/rom_loader.v rtl/spi_port.v sim/w25q16_model.v > /tmp/rlmut/b.log 2>&1; then
    printf '  %-38s %s\n' "$1" "$(/tmp/rlmut/obj/mt 2>&1 | grep -oE 'ALL PASS \([0-9]+ checks\)|=== [0-9]+ error\(s\) ===|timeout -- the loader never' | head -1)"
  else printf '  %-38s BUILD FAILED\n' "$1"; fi
}
mut "byte order swapped"         "word16[15:8] <= spi_rx_byte;" "word16[7:0] <= spi_rx_byte;"
mut "bank 1 copied for one-bank" "if (!bank1 && img_len == len_1m) begin" "if (!bank1) begin"
mut "read-back verify skipped"   "                        state   <= S_VF_REQ;" "                        state   <= S_FINISH;"
mut "mid-copy abort removed"     "end else if (ld_busy && prog_det) begin" "end else if (1'b0) begin"
mut "checksum stride wrong"      "                        if (sum_b[0])
                            run_sum <= rot_add(run_sum, {word32[23:0], spi_rx_byte});" "                        if (sum_b[1])
                            run_sum <= rot_add(run_sum, {word32[23:0], spi_rx_byte});"
mut "stream checksum not checked" "                    end else if (run_sum != img_sum) begin" "                    end else if (1'b0) begin"
echo
echo "NOT distinguishable by this bench: the PROG_DET check in S_IDLE."
echo "Removing it still yields FAIL_PROG, no SCLK and no writes, because the"
echo "mid-copy abort catches the same condition a clock or two later. It is"
echo "redundant belt-and-braces that keeps ld_busy from glitching, not a"
echo "guard this bench proves."
