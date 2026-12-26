#!/usr/bin/env python3
# Run and compare regressions.
import argparse
import csv
import datetime as dt
import json
import math
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from collections import Counter
from xml.etree import ElementTree as ET

from spi_suite import cases as spi_cases

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
SCHEMA = 1
GOOD = {"PASS", "XFAIL"}
BIN_NAME = re.compile(r"[A-Za-z0-9_.:-]+")


def dump(path, value):
    # Write consistent JSON.
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def read(path):
    # Read saved JSON.
    return json.loads(Path(path).read_text(encoding="utf-8"))


def case_id(case):
    # Identify seed and test.
    seed = case["seed"]
    return f'{case["name"]}__seed_{seed if seed is not None else "default"}'


def validate(cases):
    # Reject malformed manifests.
    if not isinstance(cases, list) or not cases:
        raise ValueError("manifest needs a nonempty cases array")
    seen = set()
    for c in cases:
        if not isinstance(c, dict):
            raise ValueError("each case must be an object")
        name = c.get("name")
        if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_.-]{1,180}", name):
            raise ValueError("case names need 1-180 safe characters")
        seed = c.setdefault("seed", None)
        if seed is not None and (type(seed) is not int or not 0 <= seed <= 2147483647):
            raise ValueError("seed must be null or a nonnegative signed 32-bit integer")
        c.setdefault("expect", "PASS")
        c.setdefault("format", "uvm")
        c.setdefault("coverage_bins", [])
        if c["format"] not in ("spi", "uvm") or c["expect"] not in ("PASS", "FAIL"):
            raise ValueError("format must be spi/uvm and expect must be PASS/FAIL")

        # Validate expected failures.
        if c["expect"] == "FAIL":
            pattern = c.get("required_failure")
            if not isinstance(pattern, str) or not pattern or re.compile(pattern).search(""):
                raise ValueError("negative test needs a specific nonempty failure regex")
            allowed = c.get("allowed_error_ids")
            if allowed is not None and (not isinstance(allowed, list) or not allowed
                    or not all(isinstance(i, str) and i for i in allowed)):
                raise ValueError("allowed_error_ids must contain nonempty strings")
            codes = c.get("expected_returncodes")
            if codes is not None and (not isinstance(codes, list) or not codes
                    or not all(type(i) is int and 0 <= i <= 125 for i in codes)):
                raise ValueError("expected_returncodes must contain exit codes 0-125")

        # Validate argument vectors.
        for key in ("argv", "compile"):
            args = c.get(key)
            if key == "compile" and args is None:
                continue
            if not isinstance(args, list) or not args or not all(isinstance(a, str) and "\0" not in a for a in args) or not args[0]:
                raise ValueError(f"{key} must be a nonempty argument array")
            if seed is None and any("{seed}" in a for a in args):
                raise ValueError("seed placeholder requires an explicit seed")
        bins = c["coverage_bins"]
        if not isinstance(bins, list) or not all(isinstance(b, str) and BIN_NAME.fullmatch(b) for b in bins):
            raise ValueError("coverage_bins must be valid bin names")
        if len(bins) != len(set(bins)):
            raise ValueError("duplicate coverage bin")
        for key in ("expected_transfers", "expected_stimulus_count"):
            if key in c and (type(c[key]) is not int or c[key] < 1):
                raise ValueError(f"{key} must be a positive integer")
        for key in ("require_seed_echo", "require_stimulus"):
            if key in c and type(c[key]) is not bool:
                raise ValueError(f"{key} must be boolean")
        if c.get("require_seed_echo") and seed is None:
            raise ValueError("seed echo requires an explicit seed")
        ident = case_id(c)
        if ident in seen:
            raise ValueError(f"duplicate case: {ident}")
        seen.add(ident)
    return cases


def expand(cases):
    # Expand named seed sets.
    if not isinstance(cases, list) or not cases:
        raise ValueError("manifest needs a nonempty cases array")
    expanded = []
    for c in cases:
        if not isinstance(c, dict):
            raise ValueError("each case must be an object")
        if "seeds" in c:
            if "seed" in c or not isinstance(c["seeds"], list) or not c["seeds"]:
                raise ValueError("seeds needs a nonempty list without seed")
            for seed in c["seeds"]:
                expanded.append(dict({k: v for k, v in c.items() if k != "seeds"}, seed=seed))
        else:
            expanded.append(dict(c))
    return validate(expanded)


def args_for(argv, root, seed):
    # Expand known placeholders only.
    values = {"root": str(root), "seed": str(seed)}
    return [re.sub(r"\{(root|seed)\}", lambda m: values[m[1]], a) for a in argv]


def execute(argv, cwd, log, timeout):
    # Isolate simulator processes.
    start = time.monotonic()
    try:
        with log.open("w", encoding="utf-8") as out:
            proc = subprocess.Popen(argv, cwd=cwd, stdout=out, stderr=subprocess.STDOUT,
                                    start_new_session=(os.name == "posix"))
            try:
                proc.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                if os.name == "posix":
                    # Stop descendants before escalation.
                    try:
                        os.killpg(proc.pid, signal.SIGTERM)
                        proc.wait(timeout=1)
                    except (ProcessLookupError, subprocess.TimeoutExpired):
                        pass
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                else:
                    proc.kill()
                proc.wait()
                raise
        return {"returncode": proc.returncode, "duration_s": round(time.monotonic()-start, 3), "state": "exited"}
    except subprocess.TimeoutExpired:
        with log.open("a", encoding="utf-8") as out:
            out.write("\nREGRESSION: wall-clock timeout\n")
        return {"returncode": None, "duration_s": round(time.monotonic()-start, 3), "state": "timeout"}
    except OSError as ex:
        log.write_text(f"REGRESSION: cannot launch: {ex}\n", encoding="utf-8")
        return {"returncode": None, "duration_s": round(time.monotonic()-start, 3), "state": "launch_error"}


def parse(log, fmt, timeout=30):
    # Decode structured Perl output.
    proc = subprocess.run(["perl", str(HERE/"parse_log.pl"), str(log), fmt],
                          capture_output=True, text=True, check=True, timeout=timeout)
    return json.loads(proc.stdout)


def run_one(case, root, out, timeout):
    # Create isolated working directory.
    ident = case_id(case)
    directory = out/"runs"/ident
    directory.mkdir(parents=True)
    (directory/"build").mkdir()
    seed = case["seed"]
    argv = args_for(case["argv"], root, seed)
    result = {"id": ident, "case": case, "argv": argv, "compile_argv": None,
              "log": f"runs/{ident}/sim.log", "coverage": {}, "issues": [],
              "outcome": "NOT_RUN", "status": "ERROR", "category": "infrastructure"}
    # Build before simulation.
    if case.get("compile"):
        build = args_for(case["compile"], root, seed)
        result["compile_argv"] = build
        result["compile_result"] = execute(build, directory, directory/"compile.log", timeout)
        if result["compile_result"]["returncode"] != 0:
            result["category"] = "compile_" + ("failure" if result["compile_result"]["state"] == "exited" else result["compile_result"]["state"])
            result["log"] = f"runs/{ident}/compile.log"
            return result
    # Execute the simulation.
    log = directory/"sim.log"
    result["process"] = execute(argv, directory, log, timeout)
    if result["process"]["state"] != "exited":
        result["category"] = result["process"]["state"]
        return result
    try:
        parsed = parse(log, case["format"], timeout=min(timeout, 60))
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as ex:
        result["category"] = "parser_error"
        result["parser_error"] = str(ex)
        return result
    result.update(parsed)
    rc = result["process"]["returncode"]
    categories = Counter(i["category"] for i in result["issues"] if i["severity"] in ("ERROR","FATAL"))
    # Reject abnormal termination.
    if rc < 0 or rc >= 126:
        result.update(status="ERROR", category="crash" if rc < 0 or rc >= 128 else "infrastructure")
    elif seed is not None and parsed.get("observed_seed") is not None and parsed["observed_seed"] != seed:
        result.update(status="ERROR", category="seed_mismatch")
    elif case.get("require_seed_echo") and parsed.get("observed_seed") is None:
        result.update(status="ERROR", category="missing_seed")
    elif case.get("require_stimulus") and not parsed.get("stimulus_count"):
        result.update(status="ERROR", category="missing_stimulus")
    elif "expected_stimulus_count" in case and parsed.get("stimulus_count") != case["expected_stimulus_count"]:
        result.update(status="FAIL", category="stimulus_count")
    elif "expected_transfers" in case and parsed.get("transfers") != case["expected_transfers"]:
        result.update(status="FAIL", category="transfer_count")
    elif case["expect"] == "FAIL":
        # Match actual failure evidence.
        issues = [i for i in result["issues"] if i["severity"] in ("ERROR", "FATAL")]
        evidence = [i["line"] for i in issues]
        if parsed.get("terminal_line"):
            evidence.append(parsed["terminal_line"])
        matched = any(re.search(case["required_failure"], line) for line in evidence)
        allowed = case.get("allowed_error_ids")
        unexpected_ids = {i["id"] for i in issues if i["id"] in ("LOG_FORMAT", "UVM_SUMMARY")
                          or i["category"] in ("timeout", "infrastructure")
                          or (allowed is not None and i["id"] not in allowed)}
        if case["format"] == "uvm" and allowed is None:
            # Require matching UVM errors.
            unexpected_ids.update(i["id"] for i in issues
                                  if not re.search(case["required_failure"], i["line"]))
        if unexpected_ids:
            result["unexpected_error_ids"] = sorted(unexpected_ids)
        allowed_codes = case.get("expected_returncodes", list(range(126)))
        if parsed["outcome"] == "FAIL" and parsed["complete"] and matched and not unexpected_ids and rc in allowed_codes:
            result.update(status="XFAIL", category="expected_negative")
        elif parsed["outcome"] == "PASS" and rc == 0:
            result.update(status="XPASS", category="unexpected_pass")
        else:
            result.update(status="FAIL", category="wrong_failure")
    elif parsed["outcome"] == "PASS" and rc == 0:
        # Check required functional bins.
        missing = sorted(set(case["coverage_bins"])-{b for b,h in result["coverage"].items() if h>0})
        result.update(status="FAIL" if missing else "PASS", category="coverage" if missing else "none",
                      missing_bins=missing)
    elif parsed["outcome"] == "INCOMPLETE" and rc == 0:
        result.update(status="FAIL", category="missing_completion")
    else:
        result.update(status="FAIL", category=categories.most_common(1)[0][0] if categories else "simulator_exit")
    return result


def revision(root):
    # Record source revision.
    try:
        return subprocess.check_output(["git","rev-parse","HEAD"],cwd=root,text=True,stderr=subprocess.DEVNULL).strip()
    except (OSError,subprocess.CalledProcessError):
        return None


def aggregate(results):
    # Merge passing coverage bins.
    planned = {b for r in results if r["case"]["expect"] == "PASS" for b in r["case"]["coverage_bins"]}
    observed = {b for r in results if r["status"] == "PASS" for b,h in r["coverage"].items() if h>0}
    covered = sorted(planned & observed)
    # Group unexpected failures.
    signatures = {}
    for r in results:
        if r["status"] in GOOD:
            continue
        issues = [x for x in r["issues"] if x["severity"] in ("ERROR","FATAL")]
        for issue in issues or [dict(signature=r["category"],category=r["category"],sample=r["category"],count=1)]:
            key = issue["signature"]
            group = signatures.setdefault(key,dict(category=issue["category"],sample=issue["sample"],occurrences=0,cases=[]))
            group["occurrences"] += issue["count"]
            if r["id"] not in group["cases"]:
                group["cases"].append(r["id"])
    return {"statuses":dict(Counter(r["status"] for r in results)),
            "coverage":{"planned":sorted(planned),"covered":covered,"missing":sorted(planned-observed),
                        "observed":sorted(observed),"percent":round(100*len(covered)/len(planned),2) if planned else None},
            "failure_groups":signatures}


def report(out, results, root, timeout):
    # Write replay metadata.
    stats = aggregate(results)
    data = {"schema":SCHEMA,"created_utc":dt.datetime.now(dt.timezone.utc).isoformat(),
            "revision":revision(root),"root":str(root),"timeout_s":timeout,"results":results,**stats}
    dump(out/"summary.json",data)
    # Write tabular results.
    with (out/"runs.csv").open("w",newline="",encoding="utf-8") as handle:
        writer=csv.writer(handle)
        writer.writerow(["id","seed","expected","status","category","seconds","returncode","log"])
        for r in results:
            proc=r.get("process",r.get("compile_result",{}))
            writer.writerow([r["id"],r["case"]["seed"],r["case"]["expect"],r["status"],r["category"],
                             proc.get("duration_s"),proc.get("returncode"),r["log"]])
    # Keep per-case coverage.
    with (out/"coverage.csv").open("w",newline="",encoding="utf-8") as handle:
        writer=csv.writer(handle)
        writer.writerow(["id","status","bin","expected","hits"])
        for r in results:
            for b in sorted(set(r["case"]["coverage_bins"])|set(r["coverage"])):
                writer.writerow([r["id"],r["status"],b,b in r["case"]["coverage_bins"],r["coverage"].get(b,0)])
    # Export CI test results.
    failing = [r for r in results if r["status"] not in GOOD]
    failed_ids = {r["id"] for r in failing}
    suite=ET.Element("testsuite",name="verification_regression",tests=str(len(results)),failures=str(len(failing)))
    for r in results:
        node=ET.SubElement(suite,"testcase",name=r["id"],classname=r["case"]["format"],
                           time=str(r.get("process",{}).get("duration_s",0)))
        if r["id"] in failed_ids:
            ET.SubElement(node,"failure",message=r["category"]).text=r["log"]
    ET.ElementTree(suite).write(out/"junit.xml",encoding="utf-8",xml_declaration=True)
    # Render readable report.
    lines=["# Regression report","",f"Revision: {data['revision'] or 'unavailable'}","",
           "| Status | Count |","|---|---:|"]
    lines.extend(f"| {s} | {n} |" for s,n in sorted(stats["statuses"].items()))
    cov=stats["coverage"]
    lines += ["","## Functional coverage (passing positive runs only)","",
              f"Planned bins hit: {len(cov['covered'])}/{len(cov['planned'])} ({cov['percent']}%)" if cov["planned"] else "No explicit coverage plan supplied; percentage unavailable.",
              "","Missing: "+(", ".join(cov["missing"]) or "none"),"","## Failure groups",""]
    for group in stats["failure_groups"].values():
        lines += [f"- **{group['category']}** — {group['occurrences']} occurrences in {len(group['cases'])} cases.",
                  f"  First diagnostic: {group['sample']}",f"  Cases: {', '.join(group['cases'])}"]
    if not stats["failure_groups"]:
        lines.append("No unexpected failures.")
    lines += ["","Raw logs, CSV, JUnit and replay metadata accompany this report.",""]
    (out/"report.md").write_text("\n".join(lines),encoding="utf-8")
    print(f"{out}: {stats['statuses']}; coverage {cov['percent']}%")
    return int(bool(failing))


def run_all(cases, root, out, jobs, timeout):
    # Validate execution limits.
    if not cases or type(jobs) is not int or jobs < 1 or not isinstance(timeout, (int, float)) or not math.isfinite(timeout) or timeout <= 0:
        raise ValueError("need matching cases, positive jobs and finite timeout")
    if not root.is_dir():
        raise ValueError("source root must be a directory")
    # Prevent overwriting previous runs.
    out = out.resolve()
    out.mkdir(parents=True,exist_ok=False)
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        results=list(pool.map(lambda c:run_one(c,root,out,timeout),cases))
    return report(out,results,root,timeout)


def result_index(data):
    # Reject ambiguous report identifiers.
    if not isinstance(data, dict) or data.get("schema", SCHEMA) != SCHEMA:
        raise ValueError("unsupported report schema")
    results = data.get("results")
    if not isinstance(results, list):
        raise ValueError("report needs results array")
    index = {}
    for result in results:
        if not isinstance(result, dict) or not isinstance(result.get("id"), str) or result.get("status") not in GOOD | {"ERROR", "FAIL", "XPASS"}:
            raise ValueError("invalid report result")
        ident = result["id"]
        if ident in index:
            raise ValueError(f"duplicate report result: {ident}")
        index[ident] = result
    return index


def compare(old, new):
    # Compare equivalent case identifiers.
    old_ids = result_index(old)
    new_ids = result_index(new)
    common = old_ids.keys() & new_ids.keys()
    changed_config = []
    lost_case_coverage = {}
    for ident in sorted(common):
        previous, current = old_ids[ident], new_ids[ident]
        if previous.get("case") != current.get("case"):
            changed_config.append(ident)
        before = {b for b, hits in previous.get("coverage", {}).items() if hits > 0}
        after = {b for b, hits in current.get("coverage", {}).items() if hits > 0}
        lost = sorted(before - after)
        if lost and previous["status"] == "PASS":
            lost_case_coverage[ident] = lost

    # Report status and coverage.
    return {"baseline_revision": old.get("revision"), "current_revision": new.get("revision"),
            "added": sorted(new_ids.keys() - old_ids.keys()),
            "removed": sorted(old_ids.keys() - new_ids.keys()),
            "changed_configuration": changed_config,
            "new_failures": sorted(i for i in new_ids if new_ids[i]["status"] not in GOOD
                                   and (i not in old_ids or old_ids[i]["status"] in GOOD)),
            "fixed": sorted(i for i in common if old_ids[i]["status"] not in GOOD and new_ids[i]["status"] in GOOD),
            "changed": {i: [old_ids[i]["status"], new_ids[i]["status"]] for i in sorted(common)
                        if old_ids[i]["status"] != new_ids[i]["status"]},
            "new_failure_groups": sorted(new["failure_groups"].keys() - old["failure_groups"].keys()),
            "lost_coverage": sorted(set(old["coverage"]["covered"]) - set(new["coverage"]["covered"])),
            "lost_case_coverage": lost_case_coverage,
            "gained_coverage": sorted(set(new["coverage"]["covered"]) - set(old["coverage"]["covered"]))}


def replay_check(previous, current):
    # Compare reproducible simulation evidence.
    keys = ("status", "outcome", "observed_seed", "coverage", "transfers",
            "checker_frames", "stimulus_count", "stimulus_sha256")
    mismatches = {k: [previous.get(k), current.get(k)] for k in keys
                  if previous.get(k) != current.get(k)}
    before = {i["signature"]: i["count"] for i in previous.get("issues", [])}
    after = {i["signature"]: i["count"] for i in current.get("issues", [])}
    if before != after:
        mismatches["diagnostics"] = [before, after]
    return {"id": previous["id"], "matched": not mismatches, "differences": mismatches}


def main(argv=None):
    cli=argparse.ArgumentParser(description="Run and compare simulator regressions")
    # Define command interfaces.
    sub=cli.add_subparsers(dest="command",required=True)
    run=sub.add_parser("run")
    choice=run.add_mutually_exclusive_group(required=True)
    choice.add_argument("--spi",action="store_true")
    choice.add_argument("--manifest",type=Path)
    run.add_argument("--seeds",type=int,nargs="*",default=[1,2,3,4,5])
    run.add_argument("--match",help="regex filter on case ID")
    run.add_argument("--root", type=Path, default=ROOT)
    run.add_argument("--out", type=Path, required=True)
    run.add_argument("--jobs", type=int, default=4)
    run.add_argument("--timeout", type=float, default=120)
    replay=sub.add_parser("replay")
    replay.add_argument("summary",type=Path)
    replay.add_argument("--id",required=True)
    replay.add_argument("--root",type=Path,default=ROOT)
    replay.add_argument("--out",type=Path,required=True)
    diff=sub.add_parser("compare")
    diff.add_argument("baseline",type=Path)
    diff.add_argument("current",type=Path)
    diff.add_argument("--out",type=Path)
    try:
        ns=cli.parse_args(argv)
        if ns.command == "compare":
            changes=compare(read(ns.baseline),read(ns.current))
            if ns.out: dump(ns.out,changes)
            print(json.dumps(changes,indent=2))
            return int(any(changes[k] for k in ("new_failures", "lost_coverage", "lost_case_coverage", "removed", "changed_configuration")))
        if ns.command == "replay":
            old=read(ns.summary)
            selected = result_index(old).get(ns.id)
            if selected is None:
                raise ValueError(f"unknown case ID {ns.id}")
            if old.get("revision") and old["revision"]!=revision(ns.root):
                print("WARNING: source revision differs from baseline; use the original checkout for exact replay",file=sys.stderr)
            # Replay and compare stimulus.
            rc = run_all(validate([selected["case"]]), ns.root.resolve(), ns.out, 1, old["timeout_s"])
            current = read(ns.out / "summary.json")["results"][0]
            check = replay_check(selected, current)
            dump(ns.out / "replay_check.json", check)
            print("Replay:", "MATCH" if check["matched"] else "DIFFERENT")
            return int(bool(rc or not check["matched"]))
        cases=validate(spi_cases(ns.seeds)) if ns.spi else expand(read(ns.manifest)["cases"])
        if ns.match: cases=[c for c in cases if re.search(ns.match,case_id(c))]
        return run_all(cases,ns.root.resolve(),ns.out,ns.jobs,ns.timeout)
    except (ValueError, KeyError, TypeError, OSError, re.error) as exc:
        cli.error(str(exc))


if __name__ == "__main__":
    sys.exit(main())
