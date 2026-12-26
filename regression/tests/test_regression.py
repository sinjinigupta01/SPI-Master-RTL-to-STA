import json
from pathlib import Path
import sys
import tempfile
import unittest

REG = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REG))
import run
from spi_suite import cases


class LogParserTests(unittest.TestCase):
    def parse(self, text, fmt="uvm"):
        # Parse an isolated fixture.
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)/"log"
            p.write_text(text)
            return run.parse(p, fmt)

    def test_uvm_pass_and_summary_not_messages(self):
        # Separate summary from diagnostics.
        r=self.parse("# UVM_INFO @ 0: reporter [RNTST] Running test foo\n"
                     "# UVM_WARNING @ 10: agent [WARN] benign\n"
                     "# UVM_ERROR : 0\n# UVM_FATAL : 0\n"
                     "COVERAGE: bin=read.ok hits=4\n")
        self.assertEqual(r["outcome"],"PASS")
        self.assertEqual(r["uvm_messages"],{"INFO":1,"WARNING":1})
        self.assertEqual(r["coverage"],{"read.ok":4})

    def test_uvm_duplicate_mismatch(self):
        # Group equivalent mismatches.
        r=self.parse("UVM_ERROR @ 1: sb [MISMATCH] expected 0xAB actual 0x10\n"
                     "UVM_ERROR @ 2: sb [MISMATCH] expected 0xBC actual 0x20\n"
                     "UVM_ERROR : 2\nUVM_FATAL : 0\n")
        self.assertEqual(r["outcome"],"FAIL")
        self.assertEqual(len(r["issues"]),1)
        self.assertEqual(r["issues"][0]["category"],"data_mismatch")
        self.assertEqual(r["issues"][0]["count"],2)

    def test_summary_only_and_fatal_override_pass(self):
        # Reject inconsistent UVM counts.
        self.assertEqual(self.parse("UVM_ERROR : 1\nUVM_FATAL : 0\n")["outcome"],"FAIL")
        self.assertEqual(self.parse("UVM_INFO @ 0: reporter [START] start\n")["outcome"],"INCOMPLETE")
        self.assertEqual(self.parse("UVM_ERROR @ 1: sb [X] mismatch\nUVM_ERROR : 0\nUVM_FATAL : 0\n")["outcome"],"FAIL")

    def test_spi_master_coverage(self):
        # Check native bin extraction.
        r=self.parse("Regression seed: 7\nCoverage (transfers per mode x MOSI pattern):\n"
                     "  0 1 2 3 4\n  1 0 2 3 4\n"
                     "start ignored while busy: 1, reset mid-transfer recovered: 4\n"
                     "Protocol checker: 128 frames checked, 0 errors\nPASS: 128 transfers, 0 errors\n","spi")
        self.assertEqual(r["outcome"],"PASS")
        self.assertEqual(r["coverage"]["mode1.all0"],0)
        self.assertEqual(r["coverage"]["mode0.other"],4)
        self.assertEqual(r["observed_seed"],7)

    def test_spi_fatal_and_timeout(self):
        # Catch native fatal errors.
        r=self.parse("FATAL: rtl/spi_master.sv:1: spi_master: CLK_DIV must be >= 2\n","spi")
        self.assertEqual(r["outcome"],"FAIL")
        self.assertEqual(r["issues"][0]["category"],"configuration")
        self.assertIn("CLK_DIV",r["issues"][0]["sample"])
        self.assertEqual(self.parse("FAIL: timeout\n","spi")["issues"][0]["category"],"timeout")
        self.assertEqual(self.parse("PASS: 8 transfers, 0 errors\nERROR: checker: invalid SCLK\n","spi")["outcome"],"FAIL")


    def test_conflicting_summaries_and_bins(self):
        # Reject contradictory summary records.
        parsed = self.parse("UVM_ERROR : 1\nUVM_ERROR : 0\nUVM_FATAL : 0\n")
        self.assertEqual(parsed["outcome"], "FAIL")
        self.assertTrue(any(i["id"] == "LOG_FORMAT" for i in parsed["issues"]))
        parsed = self.parse("COVERAGE: bin=read.ok hits=0\nCOVERAGE: bin=read.ok hits=1\nUVM_ERROR : 0\nUVM_FATAL : 0\n")
        self.assertEqual(parsed["outcome"], "FAIL")

    def test_missing_summary_and_native_errors(self):
        # Reject unfinished or crashed logs.
        self.assertEqual(self.parse("UVM_ERROR : 0\n")["outcome"], "INCOMPLETE")
        self.assertEqual(self.parse("PASS: 0 transfers, 0 errors\n", "spi")["outcome"], "FAIL")
        self.assertEqual(self.parse("# ** Error: broken\nUVM_ERROR : 0\nUVM_FATAL : 0\n")["outcome"], "FAIL")

class RunnerTests(unittest.TestCase):
    def setUp(self):
        # Create temporary test workspace.
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)
        self.out=self.root/"out"
        self.out.mkdir()

    def case(self,name,code,**kwargs):
        # Build executable fixture case.
        return dict(name=name,seed=4,format="uvm",argv=[sys.executable,"-c",code],**kwargs)

    def test_parallel_runner_negative_fail_and_incomplete(self):
        # Check mixed regression outcomes.
        good=self.case("good","print('UVM_ERROR : 0\\nUVM_FATAL : 0\\nCOVERAGE: bin=ok hits=1')",coverage_bins=["ok"])
        bad=self.case("bad","print('UVM_ERROR @ 2: sb [MISMATCH] data mismatch\\nUVM_ERROR : 1\\nUVM_FATAL : 0')")
        neg=self.case("negative","print('UVM_FATAL @ 1: top [CFG] invalid parameter\\nUVM_ERROR : 0\\nUVM_FATAL : 1'); raise SystemExit(1)",expect="FAIL",required_failure="invalid parameter")
        wrong=self.case("wrong","print('UVM_FATAL @ 2: top [OTHER] missing license\\nUVM_ERROR : 0\\nUVM_FATAL : 1')",expect="FAIL",required_failure="invalid parameter")
        incomplete=self.case("incomplete","print('started')")
        xpass=self.case("xpass","print('UVM_ERROR : 0\\nUVM_FATAL : 0')",expect="FAIL",required_failure="invalid parameter")
        rc=run.run_all(run.validate([good,bad,neg,wrong,incomplete,xpass]),self.root,self.root/"batch",3,5)
        self.assertEqual(rc,1)
        data=run.read(self.root/"batch"/"summary.json")
        self.assertEqual(data["statuses"],{"FAIL":3,"PASS":1,"XFAIL":1,"XPASS":1})
        self.assertEqual(data["coverage"]["percent"],100)
        self.assertTrue((self.root/"batch"/"junit.xml").exists())
        self.assertTrue((self.root/"batch"/"coverage.csv").exists())
        self.assertEqual(run.main(["replay",str(self.root/"batch"/"summary.json"),"--id","good__seed_4","--out",str(self.root/"replay"),"--root",str(self.root)]),0)

    def test_process_errors_and_missing_coverage(self):
        # Exercise infrastructure failures.
        cases=[self.case("timeout","import time; time.sleep(2)"),
               self.case("bad_compile","print('not run')",compile=[sys.executable,"-c","raise SystemExit(1)"]),
               self.case("exit","print('UVM_ERROR : 0\\nUVM_FATAL : 0'); raise SystemExit(2)"),
               self.case("hole","print('UVM_ERROR : 0\\nUVM_FATAL : 0')",coverage_bins=["missing"]),
               dict(name="launch",seed=None,format="uvm",argv=["no-such-simulator-xyz"])]
        run.run_all(run.validate(cases),self.root,self.root/"batch",3,.3)
        results=run.read(self.root/"batch"/"summary.json")["results"]
        self.assertEqual([r["category"] for r in results],["timeout","compile_failure","simulator_exit","coverage","launch_error"])


    def test_negative_must_not_mask_unrelated_error(self):
        # Reject unrelated negative errors.
        case=self.case("negative", "print('UVM_ERROR @ 1: sb [EXPECTED] deliberate mismatch\\nUVM_ERROR @ 2: sb [UNRELATED] SPI mismatch\\nUVM_ERROR : 2\\nUVM_FATAL : 0')",
                       expect="FAIL",required_failure=r"\[EXPECTED\]",allowed_error_ids=["EXPECTED"])
        result=run.run_one(run.validate([case])[0],self.root,self.out,5)
        self.assertEqual(result["status"],"FAIL")
        self.assertEqual(result["unexpected_error_ids"],["UNRELATED"])

    def test_negative_requires_failure_evidence(self):
        # Match diagnostics, not chatter.
        case = self.case("wrong_evidence",
                         "print('UVM_INFO @ 0: test [EXPECTED] intended\\nUVM_ERROR @ 1: test [OTHER] mismatch\\nUVM_ERROR : 1\\nUVM_FATAL : 0')",
                         expect="FAIL", required_failure=r"\[EXPECTED\]")
        result = run.run_one(run.validate([case])[0], self.root, self.out, 5)
        self.assertEqual(result["status"], "FAIL")
        case = self.case("truncated",
                         "print('UVM_ERROR @ 1: test [EXPECTED] mismatch')",
                         expect="FAIL", required_failure=r"\[EXPECTED\]")
        result = run.run_one(run.validate([case])[0], self.root, self.out, 5)
        self.assertEqual(result["status"], "FAIL")

    def test_wrong_exit_and_missing_seed(self):
        # Reject false negative success.
        case = self.case("crashed",
                         "print('UVM_ERROR @ 1: test [EXPECTED] mismatch\\nUVM_ERROR : 1\\nUVM_FATAL : 0'); raise SystemExit(139)",
                         expect="FAIL", required_failure=r"\[EXPECTED\]")
        result = run.run_one(run.validate([case])[0], self.root, self.out, 5)
        self.assertEqual(result["category"], "crash")
        case = self.case("missing_seed", "print('UVM_ERROR : 0\\nUVM_FATAL : 0')",
                         require_seed_echo=True)
        result = run.run_one(run.validate([case])[0], self.root, self.out, 5)
        self.assertEqual(result["category"], "missing_seed")

    def test_trace_count_and_replay(self):
        # Compare actual stimulus hashes.
        code = "print('STIMULUS: mtx=ab stx=cd\\nUVM_ERROR : 0\\nUVM_FATAL : 0')"
        case = self.case("stimulus", code, expected_stimulus_count=1)
        previous = run.run_one(run.validate([case])[0], self.root, self.out, 5)
        self.assertEqual(previous["status"], "PASS")
        self.assertEqual(previous["stimulus_count"], 1)
        self.assertEqual(len(previous["stimulus_sha256"]), 64)
        case = self.case("different", code.replace("ab", "01"), expected_stimulus_count=1)
        current = run.run_one(run.validate([case])[0], self.root, self.out, 5)
        check = run.replay_check(previous, current)
        self.assertFalse(check["matched"])
        self.assertIn("stimulus_sha256", check["differences"])

    def test_malformed_manifests(self):
        # Reject invalid input early.
        for entries in ([], {}, [None], [{"name": 3, "argv": ["sim"]}],
                        [{"name": "a", "seeds": [], "argv": ["sim"]}],
                        [{"name": "a", "seed": 1, "seeds": [2], "argv": ["sim"]}],
                        [{"name": "a", "argv": ["sim", "{seed}"]}],
                        [{"name": "a", "argv": ["sim"], "coverage_bins": ["x", "x"]}],
                        [{"name": "a", "argv": ["sim"], "expect": "FAIL", "required_failure": ".*"}]):
            with self.subTest(entries=entries), self.assertRaises((ValueError, TypeError)):
                run.expand(entries)

    def test_compare_per_case_coverage(self):
        # Catch masked coverage losses.
        def data(hits):
            return {"results": [{"id": "a", "status": "PASS", "coverage": {"bin": hits}},
                               {"id": "b", "status": "PASS", "coverage": {"bin": 1}}],
                    "coverage": {"covered": ["bin"]}, "failure_groups": {}}
        delta = run.compare(data(1), data(0))
        self.assertEqual(delta["lost_coverage"], [])
        self.assertEqual(delta["lost_case_coverage"], {"a": ["bin"]})

    def test_compare(self):
        # Compare baseline and current.
        def data(status,coverage):
            return {"results":[{"id":"a","status":status}],"coverage":{"covered":coverage},"failure_groups":{}}
        d=run.compare(data("PASS",["a"]),data("FAIL",[]))
        self.assertEqual(d["new_failures"],["a"])
        self.assertEqual(d["lost_coverage"],["a"])
        self.assertEqual(run.compare(data("FAIL",[]),data("PASS",["a"]))["fixed"],["a"])

    def test_spi_matrix_and_validation(self):
        # Validate native matrix size.
        matrix=run.validate(cases([1,2,3,4,5]))
        self.assertEqual(len(matrix),80)
        self.assertEqual(sum(c["expect"]=="FAIL" for c in matrix),8)
        self.assertTrue(all(c["required_failure"] for c in matrix if c["expect"]=="FAIL"))
        self.assertEqual(len(run.expand([{"name":"foo","seeds":[1,2],"argv":["sim","{seed}"]}])),2)
        with self.assertRaises(ValueError):
            run.validate([{"name":"../escape","seed":3,"argv":["x"]}])
        with self.assertRaises(ValueError):
            run.validate([{"name":"neg","expect":"FAIL","argv":["sim"]}])


if __name__=="__main__":
    unittest.main()
