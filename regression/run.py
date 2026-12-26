#!/usr/bin/env python3
"""Parallel, deterministic regression execution and failure triage (stdlib only)."""
import argparse
import csv
import datetime as dt
import json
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


def dump(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def read(path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def case_id(case):
    seed = case["seed"]
    return f'{case["name"]}__seed_{seed if seed is not None else "default"}'


def validate(cases):
    if not isinstance(cases, list) or not cases:
        raise ValueError("manifest needs a nonempty cases array")
    seen = set()
    for c in cases:
        if not isinstance(c, dict) or not re.fullmatch(r"[A-Za-z0-9_.-]+", c.get("name", "")):
            raise ValueError("case names must use letters, digits, dots, underscores or hyphens")
        if c.get("seed") is not None and (type(c["seed"]) is not int or not 0 <= c["seed"] <= 2147483647):
            raise ValueError("seed must be null or a nonnegative signed 32-bit integer")
        c.setdefault("seed", None)
        c.setdefault("expect", "PASS")
        c.setdefault("format", "uvm")
        c.setdefault("coverage_bins", [])
        if c["format"] not in ("spi", "uvm") or c["expect"] not in ("PASS", "FAIL"):
            raise ValueError("format must be spi/uvm and expect must be PASS/FAIL")
        if c["expect"] == "FAIL":
            if not c.get("required_failure"):
                raise ValueError("a negative test requires a specific failure regex")
            re.compile(c["required_failure"])
            if "allowed_error_ids" in c and (not isinstance(c["allowed_error_ids"], list)
                    or not c["allowed_error_ids"] or not all(isinstance(i, str) for i in c["allowed_error_ids"])):
                raise ValueError("allowed_error_ids must be a nonempty list of strings")
        for key in ["argv", "compile"]:
            if key == "compile" and not c.get(key):
                continue
            if not isinstance(c.get(key), list) or not c[key] or not all(isinstance(a, str) for a in c[key]):
                raise ValueError(f"{key} must be a nonempty argument array")
        if not isinstance(c["coverage_bins"], list) or not all(isinstance(b, str) for b in c["coverage_bins"]):
            raise ValueError("coverage_bins must be a list of strings")
        ident = case_id(c)
        if ident in seen:
            raise ValueError(f"duplicate case: {ident}")
        seen.add(ident)
    return cases


def expand(cases):
    expanded = []
    for c in cases:
        if "seeds" in c:
            for seed in c["seeds"]:
                expanded.append(dict({k:v for k,v in c.items() if k!="seeds"}, seed=seed))
        else:
            expanded.append(dict(c))
    return validate(expanded)


def args_for(argv, root, seed):
    return [a.replace("{root}", str(root)).replace("{seed}", str(seed if seed is not None else 0)) for a in argv]


def execute(argv, cwd, log, timeout):
    start = time.monotonic()
    try:
        with log.open("w", encoding="utf-8") as out:
            proc = subprocess.Popen(argv, cwd=cwd, stdout=out, stderr=subprocess.STDOUT,
                                    start_new_session=(os.name == "posix"))
            try:
                proc.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                if os.name == "posix":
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


def parse(log, fmt):
    proc = subprocess.run(["perl", str(HERE/"parse_log.pl"), str(log), fmt],
                          capture_output=True, text=True, check=True)
    return json.loads(proc.stdout)


def run_one(case, root, out, timeout):
    ident = case_id(case)
    directory = out/"runs"/ident
    directory.mkdir(parents=True)
    (directory/"build").mkdir()
    seed = case["seed"]
    argv = args_for(case["argv"], root, seed)
    result = {"id": ident, "case": case, "argv": argv, "compile_argv": None,
              "log": f"runs/{ident}/sim.log", "coverage": {}, "issues": [],
              "outcome": "NOT_RUN", "status": "ERROR", "category": "infrastructure"}
    if case.get("compile"):
        build = args_for(case["compile"], root, seed)
        result["compile_argv"] = build
        result["compile_result"] = execute(build, directory, directory/"compile.log", timeout)
        if result["compile_result"]["returncode"] != 0:
            result["category"] = "compile_" + ("failure" if result["compile_result"]["state"]=="exited" else result["compile_result"]["state"])
            result["log"] = f"runs/{ident}/compile.log"
            return result
    log = directory/"sim.log"
    result["process"] = execute(argv, directory, log, timeout)
    if result["process"]["state"] != "exited":
        result["category"] = result["process"]["state"]
        return result
    try:
        parsed = parse(log, case["format"])
    except (OSError, subprocess.CalledProcessError, json.JSONDecodeError) as ex:
        result["category"] = "parser_error"
        result["parser_error"] = str(ex)
        return result
    result.update(parsed)
    rc = result["process"]["returncode"]
    categories = Counter(i["category"] for i in result["issues"] if i["severity"] in ("ERROR","FATAL"))
    if rc < 0:
        result.update(status="ERROR", category="crash")
    elif seed is not None and parsed.get("observed_seed") is not None and parsed["observed_seed"] != seed:
        result.update(status="ERROR", category="seed_mismatch")
    elif case["expect"] == "FAIL":
        matched = re.search(case["required_failure"], log.read_text(encoding="utf-8", errors="replace")) is not None
        allowed = case.get("allowed_error_ids")
        unexpected_ids = ({i["id"] for i in result["issues"] if i["severity"] in ("ERROR","FATAL")}
                          - set(allowed)) if allowed is not None else set()
        if unexpected_ids:
            result["unexpected_error_ids"] = sorted(unexpected_ids)
        if parsed["outcome"]=="FAIL" and matched and not unexpected_ids:
            result.update(status="XFAIL", category="expected_negative")
        elif parsed["outcome"]=="PASS" and rc==0:
            result.update(status="XPASS", category="unexpected_pass")
        else:
            result.update(status="FAIL", category="wrong_failure")
    elif parsed["outcome"]=="PASS" and rc==0:
        missing = sorted(set(case["coverage_bins"])-{b for b,h in result["coverage"].items() if h>0})
        result.update(status="FAIL" if missing else "PASS", category="coverage" if missing else "none",
                      missing_bins=missing)
    elif parsed["outcome"]=="INCOMPLETE" and rc==0:
        result.update(status="FAIL", category="missing_completion")
    else:
        result.update(status="FAIL", category=categories.most_common(1)[0][0] if categories else "simulator_exit")
    return result


def revision(root):
    try:
        return subprocess.check_output(["git","rev-parse","HEAD"],cwd=root,text=True,stderr=subprocess.DEVNULL).strip()
    except (OSError,subprocess.CalledProcessError):
        return None


def aggregate(results):
    planned = {b for r in results if r["case"]["expect"]=="PASS" for b in r["case"]["coverage_bins"]}
    observed = {b for r in results if r["status"]=="PASS" for b,h in r["coverage"].items() if h>0}
    covered = sorted(planned & observed)
    signatures = {}
    for r in results:
        if r["status"] in ("PASS","XFAIL"):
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
    stats = aggregate(results)
    data = {"schema":SCHEMA,"created_utc":dt.datetime.now(dt.timezone.utc).isoformat(),
            "revision":revision(root),"root":str(root),"timeout_s":timeout,"results":results,**stats}
    dump(out/"summary.json",data)
    with (out/"runs.csv").open("w",newline="",encoding="utf-8") as handle:
        writer=csv.writer(handle)
        writer.writerow(["id","seed","expected","status","category","seconds","returncode","log"])
        for r in results:
            proc=r.get("process",r.get("compile_result",{}))
            writer.writerow([r["id"],r["case"]["seed"],r["case"]["expect"],r["status"],r["category"],
                             proc.get("duration_s"),proc.get("returncode"),r["log"]])
    with (out/"coverage.csv").open("w",newline="",encoding="utf-8") as handle:
        writer=csv.writer(handle)
        writer.writerow(["id","status","bin","expected","hits"])
        for r in results:
            for b in sorted(set(r["case"]["coverage_bins"])|set(r["coverage"])):
                writer.writerow([r["id"],r["status"],b,b in r["case"]["coverage_bins"],r["coverage"].get(b,0)])
    failing=[r for r in results if r["status"] not in ("PASS","XFAIL")]
    suite=ET.Element("testsuite",name="verification_regression",tests=str(len(results)),failures=str(len(failing)))
    for r in results:
        node=ET.SubElement(suite,"testcase",name=r["id"],classname=r["case"]["format"],
                           time=str(r.get("process",{}).get("duration_s",0)))
        if r in failing:
            ET.SubElement(node,"failure",message=r["category"]).text=r["log"]
    ET.ElementTree(suite).write(out/"junit.xml",encoding="utf-8",xml_declaration=True)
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
    out=out.resolve()
    out.mkdir(parents=True,exist_ok=False)
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        results=list(pool.map(lambda c:run_one(c,root,out,timeout),cases))
    return report(out,results,root,timeout)


def compare(old,new):
    old_ids={r["id"]:r for r in old["results"]}
    new_ids={r["id"]:r for r in new["results"]}
    good={"PASS","XFAIL"}
    common=old_ids.keys()&new_ids.keys()
    return {"baseline_revision":old.get("revision"),"current_revision":new.get("revision"),
            "added":sorted(new_ids.keys()-old_ids.keys()),"removed":sorted(old_ids.keys()-new_ids.keys()),
            "new_failures":sorted(i for i in new_ids if new_ids[i]["status"] not in good and (i not in old_ids or old_ids[i]["status"] in good)),
            "fixed":sorted(i for i in common if old_ids[i]["status"] not in good and new_ids[i]["status"] in good),
            "changed":{i:[old_ids[i]["status"],new_ids[i]["status"]] for i in sorted(common) if old_ids[i]["status"]!=new_ids[i]["status"]},
            "new_failure_groups":sorted(new["failure_groups"].keys()-old["failure_groups"].keys()),
            "lost_coverage":sorted(set(old["coverage"]["covered"])-set(new["coverage"]["covered"])),
            "gained_coverage":sorted(set(new["coverage"]["covered"])-set(old["coverage"]["covered"]))}


def main(argv=None):
    cli=argparse.ArgumentParser(description=__doc__)
    sub=cli.add_subparsers(dest="command",required=True)
    run=sub.add_parser("run")
    choice=run.add_mutually_exclusive_group(required=True)
    choice.add_argument("--spi",action="store_true")
    choice.add_argument("--manifest",type=Path)
    run.add_argument("--seeds",type=int,nargs="*",default=[1,2,3,4,5])
    run.add_argument("--match",help="regex filter on case ID")
    for command in [run]:
        command.add_argument("--root",type=Path,default=ROOT)
        command.add_argument("--out",type=Path,required=True)
        command.add_argument("--jobs",type=int,default=4)
        command.add_argument("--timeout",type=float,default=120)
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
        if ns.command=="compare":
            changes=compare(read(ns.baseline),read(ns.current))
            if ns.out: dump(ns.out,changes)
            print(json.dumps(changes,indent=2))
            return int(bool(changes["new_failures"] or changes["lost_coverage"]))
        if ns.command=="replay":
            old=read(ns.summary)
            selected=[r["case"] for r in old["results"] if r["id"]==ns.id]
            if not selected: raise ValueError(f"unknown case ID {ns.id}")
            if old.get("revision") and old["revision"]!=revision(ns.root):
                print("WARNING: source revision differs from baseline; use the original checkout for exact replay",file=sys.stderr)
            return run_all(validate(selected),ns.root.resolve(),ns.out,1,old["timeout_s"])
        cases=validate(spi_cases(ns.seeds)) if ns.spi else expand(read(ns.manifest)["cases"])
        if ns.match: cases=[c for c in cases if re.search(ns.match,case_id(c))]
        if not cases or ns.jobs<1 or ns.timeout<=0:
            raise ValueError("need matching cases, positive jobs and timeout")
        return run_all(cases,ns.root.resolve(),ns.out,ns.jobs,ns.timeout)
    except (ValueError,KeyError,OSError,re.error) as exc:
        cli.error(str(exc))


if __name__=="__main__":
    sys.exit(main())
