"""Run directed SPI fault experiments with Python 3 and Icarus Verilog."""
from argparse import ArgumentParser
from pathlib import Path
from subprocess import run, PIPE, STDOUT
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
MASTER = "spi_master.sv"
SLAVE = "spi_slave.sv"
# ID, file, original fragment, injected fragment, expected first diagnostic
CASES = [
    ("M1", MASTER, "sclk     <= cpol;", "sclk     <= 1'b0;", "IDLE_POLARITY"),
    ("M2", MASTER, "mosi     <= tx_data[DATA_W-1];", "mosi     <= tx_data[0];", "FIRST_BIT"),
    ("M3", MASTER, "leading ^ cpha_q;", "leading ^ cpha;", "MOSI_ORDER"),
    ("M4", MASTER, "CNT_W'(CLK_DIV - 1)", "CNT_W'(CLK_DIV)", "EDGE_DUE"),
    ("M5", MASTER, "WAIT_W'(CS_SETUP - 1)", "WAIT_W'(CS_SETUP - 2)", "EDGE_EARLY"),
    ("M6", MASTER, "done         <= 1'b0;", "done         <= done;", "DONE_WIDTH"),
    ("S1", SLAVE, "assign miso_oe = selected;", "assign miso_oe = 1'b1;", "MISO_RELEASE"),
    ("S2", SLAVE, "bit_cnt <= 0;", "bit_cnt <= bit_cnt;", "RESTART_WORD"),
    ("S3", SLAVE, "rx_data  <= {rx_shift[DATA_W-2:0], mosi_s[1]};",
     "rx_data  <= rx_shift;", "RESTART_WORD"),
    ("S4", SLAVE, "end else begin\n            rx_valid <= 1'b0;",
     "end else begin\n            rx_valid <= rx_valid;", "VALID_WIDTH"),
]


def simulate(name, sources, expected=None):
    with TemporaryDirectory() as temp:
        for path, data in sources.items():
            (Path(temp) / path).write_text(data)
        run(["iverilog", "-g2012", "-s", "tb_spi_boundaries", "-o", "sim",
             *sources, str(ROOT / "tb/tb_spi_boundaries.sv")],
            cwd=temp, check=True, timeout=30)
        result = run(["vvp", "sim"], cwd=temp, stdout=PIPE, stderr=STDOUT,
                     timeout=10, text=True)
        if expected:
            ok = result.returncode != 0 and f"CHECK[{expected}]" in result.stdout
        else:
            ok = result.returncode == 0 and "BOUNDARIES_PASS" in result.stdout
        if not ok:
            raise SystemExit(f"{name}: unexpected outcome\n{result.stdout}")
        print(name, "DETECTED " + expected if expected else "PASS")


def compare(name, sources, target=None):
    for kind in ["master", "loopback"]:
        if target == SLAVE and kind == "master":
            continue
        top = "tb_spi_" + kind
        with TemporaryDirectory() as temp:
            (Path(temp) / "build").mkdir()
            for path, data in sources.items():
                (Path(temp) / path).write_text(data)
            run(["iverilog", "-g2012", "-s", top, "-o", "sim", *sources,
                 str(ROOT / "tb/spi_protocol_checker.sv"),
                 *([str(ROOT / "tb/spi_master_model.sv")] if kind == "master" else []), str(ROOT / f"tb/{top}.sv")],
                cwd=temp, check=True, timeout=30)
            result = run(["vvp", "-n", "sim"], cwd=temp, stdout=PIPE, stderr=STDOUT,
                         text=True, timeout=30)
            lines = result.stdout.splitlines()
            issue = next((x for x in lines if x.startswith(("ERROR:", "FAIL", "FATAL:"))), None)
            if not issue and (result.returncode or not any(x.startswith("PASS:") for x in lines)):
                raise SystemExit(f"{name} {kind}: inconclusive run\n{result.stdout[-500:]}")
            if target is None and issue:
                raise SystemExit(f"Baseline failure in {kind}: {issue}")
            print(name, kind, issue or "PASS", flush=True)


def main():
    parser = ArgumentParser()
    parser.add_argument("--compare", action="store_true", help="also run default master and loopback benches")
    args = parser.parse_args()
    files = [MASTER, SLAVE, "reset_sync.sv"]
    clean = {f: (ROOT / "rtl" / f).read_text() for f in files}
    simulate("before", clean)
    if args.compare:
        compare("baseline", clean)
    for name, path, old, new, tag in CASES:
        if clean[path].count(old) != 1:
            raise SystemExit(f"{name}: review site in {path}")
        mutant = clean.copy()
        mutant[path] = clean[path].replace(old, new)
        simulate(name, mutant, tag)
        if args.compare:
            compare(name, mutant, path)
    after = {f: (ROOT / "rtl" / f).read_text() for f in files}
    if after != clean:
        raise SystemExit("Source changed during run")
    simulate("after", after)


if __name__ == "__main__":
    main()
