#!/usr/bin/env python3
"""Fail if an OpenSTA check_setup report lists anything not waived.

usage: check_waivers.py <check_setup.rpt> <waivers file (may be missing)>
Lines starting with "Warning:" are headers; every other non-empty line is a
finding (a port, pin or clock name) and must match a waiver regex.
"""

import os
import re
import sys

report, waiver_file = sys.argv[1], sys.argv[2]
waivers = []
if os.path.exists(waiver_file):
    with open(waiver_file) as f:
        waivers = [
            re.compile(pattern.rstrip("\n"))
            for pattern in f
            if pattern.strip() and not pattern.startswith("#")
        ]

unwaived, waived = [], 0
with open(report) as f:
    for line in f:
        line = line.rstrip("\n")
        if not line.strip() or line.startswith("Warning:"):
            continue
        if any(pattern.search(line) for pattern in waivers):
            waived += 1
        else:
            unwaived.append(line)

for line in unwaived:
    print("  not waived:", line.strip())
if waived:
    print(f"  {waived} check_setup finding(s) waived")
sys.exit(1 if unwaived else 0)
