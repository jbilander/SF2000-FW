#!/usr/bin/env python3
"""
driver_audit.py -- count the drivers on every output/inout of a top module.

WHY THIS EXISTS. In step 3b-i a duplicate `assign OE_ABUS = 1'b1;` survived a
revert and Quartus stopped with Error (10028), "can't resolve multiple constant
drivers". It got through two checks:

  * grep. The surviving line was written with three spaces where the grep
    pattern had one, so the search reported zero hits and that was read as
    confirmation. A negative grep is not evidence.
  * Verilator lint. Verilator tolerates multiple continuous drivers on a net;
    only Quartus objects.

So the check has to enumerate the ports and count drivers structurally. An
earlier inline version produced false "0 driver" positives for pins driven
through an instance port, and false "2 driver" positives for pins that were
read by a submodule (BOSS_3V3 and E_3V3, each 1 assign + 1 `_in` connection).
This version resolves each instance connection against the submodule's own port
list, so a READER is not counted as a driver.

Usage:  python3 -I tools/driver_audit.py rtl/main_top.v [rtl_dir]
"""

import re
import sys
import os
import glob

PORT_RE = re.compile(
    r'^\s*(input|output|inout)\s+(?:wire|reg|logic)?\s*(?:\[[^\]]*\]\s*)?([A-Za-z_]\w*)\s*[,);]',
    re.M)
MODULE_RE = re.compile(r'^\s*module\s+([A-Za-z_]\w*)', re.M)
# instance:  modname #( ... ) instname ( .p(x), ... );   or  modname instname ( ... );
INST_RE = re.compile(
    r'^[ \t]*([A-Za-z_]\w*)\s*(?:#\s*\((?:[^()]|\([^()]*\))*\)\s*)?'
    r'([A-Za-z_]\w*)\s*\(((?:[^()]|\([^()]*\))*)\)\s*;', re.M)
CONN_RE = re.compile(r'\.\s*([A-Za-z_]\w*)\s*\(((?:[^()]|\([^()]*\))*)\)')


def strip_comments(t):
    t = re.sub(r'/\*.*?\*/', '', t, flags=re.S)
    return re.sub(r'//[^\n]*', '', t)


def port_dirs(text):
    """port name -> direction, for the first module in `text`."""
    return {m.group(2): m.group(1) for m in PORT_RE.finditer(text)}


def main():
    top = sys.argv[1]
    rtldir = sys.argv[2] if len(sys.argv) > 2 else os.path.dirname(top) or '.'

    src = strip_comments(open(top, encoding='utf-8').read())

    # every module we can see, so instance ports can be resolved
    mods = {}
    for f in glob.glob(os.path.join(rtldir, '*.v')):
        t = strip_comments(open(f, encoding='utf-8').read())
        # Split on endmodule rather than on the next `module`. Slicing from one
        # module declaration to the next looked equivalent and is not: the
        # header of a module with a parameter list runs past the point the
        # second search anchors to, and the port list was being cut off, which
        # silently resolved every submodule port to None.
        for chunk in t.split('endmodule'):
            mm = MODULE_RE.search(chunk)
            if mm:
                mods[mm.group(1)] = port_dirs(chunk[mm.start():])

    dirs = port_dirs(src)
    outs = [p for p, d in dirs.items() if d in ('output', 'inout')]

    drivers = {p: {'assign': 0, 'inst': []} for p in outs}

    for m in re.finditer(r'^\s*assign\s+([A-Za-z_]\w*)', src, re.M):
        if m.group(1) in drivers:
            drivers[m.group(1)]['assign'] += 1

    for im in INST_RE.finditer(src):
        mod, inst, conns = im.group(1), im.group(2), im.group(3)
        if mod in ('module', 'if', 'for', 'case', 'while', 'always', 'assign'):
            continue
        submod = mods.get(mod, {})
        for cm in CONN_RE.finditer(conns):
            port, expr = cm.group(1), cm.group(2)
            d = submod.get(port)
            if d not in ('output', 'inout'):
                continue                       # a reader, not a driver
            for name in re.findall(r'[A-Za-z_]\w*', expr):
                if name in drivers:
                    drivers[name]['inst'].append('%s.%s' % (inst, port))

    bad_multi, bad_none = [], []
    for p in sorted(drivers):
        n = drivers[p]['assign'] + len(drivers[p]['inst'])
        if n > 1:
            bad_multi.append((p, drivers[p]))
        elif n == 0:
            bad_none.append(p)

    print("top module ports: %d (%d output/inout)" % (len(dirs), len(outs)))

    if bad_multi:
        print("\nMULTIPLE DRIVERS -- Quartus will stop with Error (10028):")
        for p, d in bad_multi:
            print("  %-16s %d assign + %s" % (p, d['assign'], d['inst'] or 'none'))
    else:
        print("\nno pin has more than one driver")

    if bad_none:
        print("\nNO DRIVER (fine for a pin only read, or one left floating):")
        for p in bad_none:
            print("  %s" % p)

    return 1 if bad_multi else 0


if __name__ == '__main__':
    sys.exit(main())
