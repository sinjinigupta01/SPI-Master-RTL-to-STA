#!/usr/bin/env python3
"""Deliberate bug injection: plant one realistic bug at a time in a copy of
the design, its constraints or its testbench, run every check, and record
which checks catch it. Bugs that no check catches ("escapes") show where the
verification or the sign-off flow has a hole.

These bugs are planted on purpose. They are not mistakes made while building
the project; those are recorded in the README and the learning journal.

Usage: scripts/inject_bugs.py   (after get_pdk.sh and build_opensta.sh)
Writes docs/injected_bugs.md; exits non-zero if any bug escapes.
"""
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORK = os.path.join(ROOT, "build", "inject")
OUT = os.path.join(ROOT, "docs", "injected_bugs.md")

# id, where, what a real engineer might do, [(file, old text, new text), ...]
BUGS = [
    ("B1", "RTL master", "Receive shift register fills from the wrong end (LSB-first receive)",
     [("rtl/spi_master.sv", "rx_shift <= {rx_shift[DATA_W-2:0], miso};",
       "rx_shift <= {miso, rx_shift[DATA_W-1:1]};")]),
    ("B2", "RTL master", "CS hold counter compares against CS_HOLD + 1 (off by one)",
     [("rtl/spi_master.sv", "if (wait_cnt == WAIT_W'(CS_HOLD)) begin",
       "if (wait_cnt == WAIT_W'(CS_HOLD + 1)) begin")]),
    ("B3", "RTL master", "busy drops when CS rises, before the CS idle gap is over",
     [("rtl/spi_master.sv", "                        in_gap   <= 1'b1;\n",
       "                        in_gap   <= 1'b1;\n                        busy     <= 1'b0;\n")]),
    ("B4", "RTL master", "Reset synchronizer bypassed: raw rst_n drives every flop",
     [("rtl/spi_master.sv",
       "reset_sync u_reset_sync (.clk(clk), .rst_n_in(rst_n), .rst_n_out(rst_n_s));",
       "assign rst_n_s = rst_n;")]),
    ("B4b", "RTL master", "Same as B4, with the synthesis upsizing guard also removed",
     [("rtl/spi_master.sv",
       "reset_sync u_reset_sync (.clk(clk), .rst_n_in(rst_n), .rst_n_out(rst_n_s));",
       "assign rst_n_s = rst_n;"),
      ("scripts/synth.sh", "select -assert-count 1 t:sky130_fd_sc_hd__dfrtp_4\n", "")]),
    ("B5", "RTL slave", "SCLK edge detect uses the first (possibly metastable) synchronizer flop",
     [("rtl/spi_slave.sv", "wire sclk_rise = ~sclk_s[2] &  sclk_s[1];",
       "wire sclk_rise = ~sclk_s[1] &  sclk_s[0];"),
      ("rtl/spi_slave.sv", "wire sclk_fall =  sclk_s[2] & ~sclk_s[1];",
       "wire sclk_fall =  sclk_s[1] & ~sclk_s[0];")]),
    ("B6", "RTL slave", "Blocking assignment mixed into a clocked block",
     [("rtl/spi_slave.sv", "        end else begin\n            rx_valid <= 1'b0;\n",
       "        end else begin\n            rx_valid = 1'b0;\n")]),
    ("B7", "SDC", "MISO hold multicycle deleted",
     [("sta/constraints/spi_master.sdc",
       "set_multicycle_path -hold  -end $mcp_hold  -from [get_ports miso]\n", "")]),
    ("B8", "SDC", "False path on MISO added to silence a timing failure",
     [("sta/constraints/spi_master.sdc",
       "set_multicycle_path -hold  -end $mcp_hold  -from [get_ports miso]\n",
       "set_multicycle_path -hold  -end $mcp_hold  -from [get_ports miso]\n"
       "set_false_path -from [get_ports miso]\n")]),
    ("B9", "SDC", "Clock period typo: 100 ns instead of 10 ns",
     [("sta/constraints/spi_master.sdc",
       "if {![info exists CLK_PERIOD]} { set CLK_PERIOD 10.0 }",
       "if {![info exists CLK_PERIOD]} { set CLK_PERIOD 100.0 }")]),
    ("B10", "Testbench + RTL", "Copy-paste bug in the master testbench's data check, plus bug B1",
     [("tb/tb_spi_master.sv", "if (rx_data !== s_tx) begin", "if (rx_data !== rx_data) begin"),
      ("rtl/spi_master.sv", "rx_shift <= {rx_shift[DATA_W-2:0], miso};",
       "rx_shift <= {miso, rx_shift[DATA_W-1:1]};")]),
    # ---- round 2: classic interview topics ----
    ("B11", "RTL reset sync", "Blocking assignments in a clocked block collapse the 2-flop synchronizer to 1 flop",
     [("rtl/reset_sync.sv", "release_meta <= 1'b1;\n            rst_n_out <= release_meta;",
       "release_meta = 1'b1;\n            rst_n_out = release_meta;")]),
    ("B12", "RTL master", "Latch: combinational block with an if and no else",
     [("rtl/spi_master.sv", "    wire sample_edge = leading ^ cpha_q;",
       "    reg sample_edge;\n    always @* begin\n        if (do_edge) sample_edge = leading ^ cpha_q;\n    end\n    //")]),
    ("B13", "RTL master", "No reset on the receive shift register (harmless: every bit is overwritten)",
     [("rtl/spi_master.sv", "            rx_shift <= 0;\n", "")]),
    ("B14", "RTL slave", "MOSI used without its synchronizer",
     [("rtl/spi_slave.sv", "rx_shift <= {rx_shift[DATA_W-2:0], mosi_s[1]};",
       "rx_shift <= {rx_shift[DATA_W-2:0], mosi};"),
      ("rtl/spi_slave.sv", "rx_data  <= {rx_shift[DATA_W-2:0], mosi_s[1]};",
       "rx_data  <= {rx_shift[DATA_W-2:0], mosi};")]),
    ("B15", "RTL master", "Off by one: frame ends one SCLK edge early",
     [("rtl/spi_master.sv", "EDGE_W'(2 * DATA_W - 1)", "EDGE_W'(2 * DATA_W - 2)")]),
    ("B16", "RTL slave", "CPHA edge mix-up: slave samples on the wrong edge",
     [("rtl/spi_slave.sv", "wire sample    = ~cs_s[2] & (cpha ? trailing : leading);",
       "wire sample    = ~cs_s[2] & (cpha ? leading : trailing);")]),
    ("B17", "SDC", "Hold multicycle on MOSI/CS set to the setup value",
     [("sta/constraints/spi_master.sdc", "set_multicycle_path -hold  -start $mcp_hold  -to $spi_out",
       "set_multicycle_path -hold  -start $mcp_setup -to $spi_out")]),
    ("B18", "SDC", "Generated clock divides by CLK_DIV instead of 2 x CLK_DIV",
     [("sta/constraints/spi_master.sdc", "-divide_by [expr {2 * $CLK_DIV}]", "-divide_by [expr {$CLK_DIV}]")]),
    ("B19", "RTL master", "Incomplete sensitivity list (simulation/synthesis mismatch)",
     [("rtl/spi_master.sv", "    wire sample_edge = leading ^ cpha_q;",
       "    reg sample_edge;\n    always @(leading) sample_edge = leading ^ cpha_q;\n    //")]),
    ("B20", "RTL master", "No reset on in_gap: X-optimism hides it in RTL simulation",
     [("rtl/spi_master.sv", "            in_gap   <= 1'b0;\n", "")]),
]

# Planted changes that are expected to pass every check because they are not
# real bugs: here, to show that not every flop needs a reset.
BENIGN = {"B13"}

CHECKS = ["Lint", "Master sim", "Slave sim", "Loopback sim", "Synthesis", "Gate sim", "STA", "CDC check"]


def sh(cmd, cwd, log):
    with open(log, "w") as f:
        r = subprocess.run(cmd, cwd=cwd, shell=True, stdout=f, stderr=subprocess.STDOUT,
                           executable="/bin/bash")
    with open(log) as f:
        return r.returncode, f.read()


def prepare(d):
    if os.path.exists(d):
        shutil.rmtree(d)
    os.makedirs(d)
    for sub in ("rtl", "tb", "sta", "scripts"):
        shutil.copytree(os.path.join(ROOT, sub), os.path.join(d, sub),
                        ignore=shutil.ignore_patterns("reports"))
    os.makedirs(os.path.join(d, "sta", "reports"))
    os.makedirs(os.path.join(d, "build"))
    for link in ("pdk", "tools"):
        os.symlink(os.path.join(ROOT, link), os.path.join(d, link))


def run_checks(d):
    """Returns {check: True if it flagged a problem}."""
    res = {}
    iv = "iverilog -g2012"
    rc, _ = sh("verilator --lint-only -Wall rtl/reset_sync.sv rtl/spi_master.sv && "
               "verilator --lint-only -Wall rtl/reset_sync.sv rtl/spi_slave.sv", d, f"{d}/lint.log")
    res["Lint"] = rc != 0
    rc, out = sh(f"{iv} -o build/m rtl/reset_sync.sv rtl/spi_master.sv tb/spi_protocol_checker.sv "
                 f"tb/spi_master_model.sv tb/tb_spi_master.sv && vvp -n build/m", d, f"{d}/master.log")
    res["Master sim"] = rc != 0 or "\nPASS" not in "\n" + out
    rc, out = sh(f"{iv} -o build/l rtl/reset_sync.sv rtl/spi_master.sv rtl/spi_slave.sv "
                 f"tb/spi_protocol_checker.sv tb/tb_spi_loopback.sv && vvp -n build/l", d, f"{d}/loop.log")
    res["Loopback sim"] = rc != 0 or "\nPASS" not in "\n" + out
    rc, out = sh(f"{iv} -o build/s rtl/reset_sync.sv rtl/spi_slave.sv tb/tb_spi_slave.sv && "
                 f"vvp -n build/s", d, f"{d}/slave.log")
    res["Slave sim"] = rc != 0 or "\nPASS" not in "\n" + out
    rc, _ = sh("scripts/synth.sh", d, f"{d}/synth.log")
    res["Synthesis"] = rc != 0
    if rc != 0:
        for c in ("Gate sim", "STA", "CDC check"):
            res[c] = None   # could not run: synthesis itself failed
        return res
    rc, _ = sh("scripts/run_gls.sh", d, f"{d}/gls.log")
    res["Gate sim"] = rc != 0
    rc, _ = sh("scripts/run_sta.sh", d, f"{d}/sta.log")
    res["STA"] = rc != 0
    rc, _ = sh("scripts/run_cdc.sh", d, f"{d}/cdc.log")
    res["CDC check"] = rc != 0
    return res


def mark(v):
    return "-" if v is None else ("**caught**" if v else "missed")


def main():
    only = sys.argv[1:]
    rows, escapes = [], []
    # sanity: the unmodified design must pass every check, or the table means nothing
    bugs = [("B0", "none", "Unmodified design (control)", [])] + BUGS
    for bid, where, what, patches in bugs:
        if only and bid not in only and bid != "B0":
            continue
        d = os.path.join(WORK, bid)
        prepare(d)
        for path, old, new in patches:
            p = os.path.join(d, path)
            text = open(p).read()
            if text.count(old) != 1:
                sys.exit(f"{bid}: patch text not found exactly once in {path}")
            open(p, "w").write(text.replace(old, new))
        res = run_checks(d)
        caught = [c for c in CHECKS if res.get(c)]
        line = ", ".join(caught) if caught else "nothing"
        print(f"{bid} ({where}) {what}: caught by {line}", flush=True)
        if bid == "B0":
            if caught:
                sys.exit("control run failed some checks: fix the flow before injecting bugs")
            continue
        if bid in BENIGN:
            if caught:
                escapes.append(bid + " (harmless change was flagged)")
            what += " *(not a bug: expected to pass)*"
        elif not caught:
            escapes.append(bid)
        rows.append(f"| {bid} | {where} | {what} | " + " | ".join(mark(res.get(c)) for c in CHECKS) + " |")
    with open(OUT, "w") as f:
        f.write("# Injected bugs\n\n")
        f.write("Generated by `scripts/inject_bugs.py`. Each bug was planted **on purpose**, one at a\n")
        f.write("time, in a copy of the project; then every check was run. \"-\" means the check could not\n")
        f.write("run because synthesis failed. The unmodified design passes every check (control run).\n\n")
        f.write("| Bug | Where | What was planted | " + " | ".join(CHECKS) + " |\n")
        f.write("| --- | --- | --- | " + " | ".join(["---"] * len(CHECKS)) + " |\n")
        f.write("\n".join(rows) + "\n")
        f.write(f"\nEscapes (caught by nothing): {', '.join(escapes) if escapes else 'none'}\n")
    print(f"escapes: {escapes or 'none'}")
    sys.exit(1 if escapes else 0)


if __name__ == "__main__":
    main()
