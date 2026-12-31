#!/bin/bash
#=============================================================================
# run_fastmem_dma.sh -- fastmem_zii + real sdram_ctrl + checking SDRAM model
#
# Covers what tb_fastmem_strap.v structurally cannot: the DMA bridge's DATA
# path. The strap bench ties ack low, so bstate never leaves B_IDLE and no
# cycle ever completes there.
#
# With --mutants it also re-runs the planted bugs, because a bench that
# passes is worth nothing until it has been shown to fail.
#=============================================================================
set -u
cd "$(dirname "$0")/.."

VL=${VERILATOR:-verilator-cli}
FLAGS="--binary -j 2 -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME
       -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --top-module tb_fastmem_dma"
SRCS_TAIL="rtl/sdram_ctrl.v sim/sdram_model_checked.v sim/tb_fastmem_dma.v"

build_run () {   # $1 = fastmem source, $2 = objdir tag
    $VL $FLAGS --Mdir "/tmp/obj_$2" -o "fmdma_$2" "$1" $SRCS_TAIL > "/tmp/bld_$2.log" 2>&1 \
        || { echo "  BUILD FAILED, see /tmp/bld_$2.log"; return 1; }
    timeout 300 "/tmp/obj_$2/fmdma_$2" 2>&1 | grep -E 'ALL PASS|FAILURES:|VIOLATION' \
        | grep -vE 'VIOLATION' | head -1
}

echo "== tb_fastmem_dma =="
RESULT=$(build_run rtl/fastmem_zii.v main)
echo "  unmutated: $RESULT"

if [ "${1:-}" != "--mutants" ]; then
    case "$RESULT" in *"ALL PASS"*) exit 0 ;; *) exit 1 ;; esac
fi

echo ""
echo "== mutants (each MUST fail; one that passes means the bench is blind) =="
cp rtl/fastmem_zii.v /tmp/fm_base.v
mutate () {
    sed "$2" /tmp/fm_base.v > /tmp/fm_m.v
    if cmp -s /tmp/fm_base.v /tmp/fm_m.v; then
        echo "  $1: SED DID NOT APPLY -- line numbers have moved"; return
    fi
    printf '  %-34s %s\n' "$1" "$(build_run /tmp/fm_m.v mut)"
}
mutate "B_DONE on as_n only"   "588s/if (cyc_n) begin/if (as_n) begin/"
mutate "fm_ack_dma drops dma_n" "440s/assign fm_ack_dma = ~fm_dtack_n & ~dma_n;/assign fm_ack_dma = ~fm_dtack_n;/"
echo ""
echo "  NOT mutated: cfgout on either /AS. as_rise feeds only cfgout_n <= ~shutup,"
echo "  and shutup is unreachable from a DMA cycle, so the change is a no-op."
