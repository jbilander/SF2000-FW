#!/bin/bash
# Run from the repo root.
#
# fastmem_zii's straps, autoconfig and decode, with no SDRAM in the loop
# (.ack tied low, so bstate never leaves B_IDLE -- right for these tests).
# This script did not exist until the OVL work; the bench was being run by
# hand, which is how sim/tb_main_top.v quietly fell behind the port list.
set -e
D=/tmp/fmst; rm -rf "$D"; mkdir -p "$D"
verilator-cli --binary -j 2 -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME \
  -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-PROCASSINIT \
  --top-module tb_fastmem_strap --Mdir "$D/obj" -o tb \
  rtl/fastmem_zii.v sim/tb_fastmem_strap.v > "$D/build.log" 2>&1
"$D/obj/tb" | tail -30
