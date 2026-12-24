# ---------------------------------------------------------------------------
# dump_io_panels.tcl -- read the two Fitter panels nobody has opened yet
#
#   quartus_sh -t dump_io_panels.tcl
#
# This replaces dump_io_panels.sh, which was a BASH script that I handed over
# with a .sh name in a session where every other script had been .tcl. Running
# it through quartus_sh gave "can't read \"-u\": no such variable", because Tcl
# was being asked to interpret `set -u`. This version is real Tcl and runs the
# way you tried to run the last one.
#
# Two warnings have been present in EVERY build of this design and have never
# been looked at:
#
#   Warning (171167): Found invalid Fitter assignments. See the Ignored
#                     Assignments panel in the Fitter Compilation Report.
#   Warning (15714):  Some pins have incomplete I/O assignments. Refer to the
#                     I/O Assignment Warnings report.
#
# Timing is met now, so this is no longer blocking. It is still worth reading:
# sdram_io_registers.tcl put FAST_OUTPUT_REGISTER on all sixteen DQ pins, and
# if any of those assignments were discarded, the Ignored Assignments panel is
# where Quartus says so -- which would mean the packing we are relying on is
# not the packing we asked for.
# ---------------------------------------------------------------------------

load_package report

project_open SF2000 -revision main_top
load_report

set wanted {
    "Ignored Assignments"
    "I/O Assignment Warnings"
}

proc dump_panel {name} {
    set rows [get_number_of_rows -name $name]
    puts ""
    puts "=============================================================="
    puts "PANEL: $name    ($rows rows including the header)"
    puts "=============================================================="
    if {$rows <= 1} {
        puts "(no entries -- panel exists but is empty)"
        return
    }
    for {set r 0} {$r < $rows} {incr r} {
        if {[catch {set row [get_report_panel_row -name $name -row $r]} err]} {
            puts "  <row $r unreadable: $err>"
            continue
        }
        puts [format "  %s" [join $row " | "]]
    }
}

set all [get_report_panel_names]
set found 0

foreach want $wanted {
    set hit 0
    foreach panel $all {
        if {[string match -nocase "*$want*" $panel]} {
            dump_panel $panel
            set hit 1
            incr found
        }
    }
    if {!$hit} {
        puts ""
        puts "NOT FOUND: no panel matching \"$want\"."
        puts "The warning fires every build, so if this is missing the panel is"
        puts "named differently in 23.1 -- the full list is printed at the end."
    }
}

# ---- every row anywhere that mentions DQ3 or DQ8 ---------------------------
# These are the two pins whose output registers refused to pack. Timing closed
# without moving them, but if anything in the report still singles them out it
# is worth seeing.
puts ""
puts "=============================================================="
puts "Any report row mentioning DQ3 or DQ8"
puts "=============================================================="
foreach panel $all {
    if {[catch {set rows [get_number_of_rows -name $panel]}]} { continue }
    for {set r 1} {$r < $rows} {incr r} {
        if {[catch {set row [get_report_panel_row -name $panel -row $r]}]} { continue }
        set line [join $row " | "]
        if {[regexp {\yDQ(3|8)\y} $line]} {
            puts [format "  \[%s\] %s" $panel $line]
        }
    }
}

if {$found == 0} {
    puts ""
    puts "=============================================================="
    puts "All panel names, since neither target was found"
    puts "=============================================================="
    foreach panel $all { puts "  $panel" }
}

unload_report
project_close
