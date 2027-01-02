#!/bin/bash
# Run from the repo root.
#
# The mapROM window and the OVL overlay, against the real sdram_ctrl and the
# timing-checking memory model. This is the FIRST bench to drive
# maprom_active high -- tb_fastmem_strap and tb_fastmem_dma both tie it low,
# so the window had never been simulated before this file existed.
set -e
D=/tmp/fmmr; rm -rf "$D"; mkdir -p "$D"
verilator-cli --binary -j 2 -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME \
  -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-PROCASSINIT -Wno-MULTIDRIVEN \
  --top-module tb_fastmem_maprom --Mdir "$D/obj" -o tb \
  rtl/fastmem_zii.v rtl/sdram_ctrl.v sim/sdram_model_checked.v \
  sim/tb_fastmem_maprom.v > "$D/build.log" 2>&1
"$D/obj/tb" | tail -45
