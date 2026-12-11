#!/usr/bin/env python3
"""Copy a Liberty file, adding `dont_use : true;` to cells synthesis must avoid.

The sky130 hd library has *lpflow* cells meant for designs with several power
domains, and *probe* cells with metal on every layer. ABC will happily pick an
lpflow isolation buffer as a plain AND-type gate, so they are marked here.
The list matches DONT_USE_CELLS in OpenROAD-flow-scripts' sky130hd config.

usage: mark_dont_use.py <in.lib> <out.lib>
"""
import re
import sys

DONT_USE = re.compile(r"sky130_fd_sc_hd__(lpflow_\w+|probec?_p_8)$")
CELL = re.compile(r'^(\s*)cell\s*\(\s*"?([\w]+)"?\s*\)\s*\{')

src, dst = sys.argv[1], sys.argv[2]
marked = 0
with open(src) as fin, open(dst, "w") as fout:
    for line in fin:
        fout.write(line)
        m = CELL.match(line)
        if m and DONT_USE.match(m.group(2)):
            fout.write(f"{m.group(1)}    dont_use : true ;\n")
            marked += 1
if marked == 0:
    sys.exit("mark_dont_use: no cells marked, Liberty format not recognized")
print(f"mark_dont_use: marked {marked} cells dont_use")
