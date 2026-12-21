#!/usr/bin/env python3
"""Tests for report.py, with invented result.json files in a temp dir."""
import json, re, subprocess, sys, tempfile, unittest
from pathlib import Path

REPORT = Path(__file__).with_name("report.py")


def run_json(arm, run_id, status="done", **over):
    r = {
        "arm": arm, "runId": run_id, "status": status, "minutes": 30,
        "suite": {"passed": 30, "total": 40, "failedIds": ["A1", "B2"]},
        "constraints": {"C1": True, "C2": False, "C3": None},
        "tokens": {"sessions": 2, "total": 100000, "orientation": 5000},
        "process": {"commits": 4, "branches": 1, "uncommittedFiles": 0,
                    "workersSpawned": 0, "reopened": 0, "asksBack": 1},
        "loadStart": 2.0, "loadEnd": 3.0, "suiteReadByAgent": False,
    }
    r.update(over)
    return r


def render(runs):
    d = tempfile.mkdtemp()
    for r in runs:
        p = Path(d) / r["runId"]
        p.mkdir()
        (p / "result.json").write_text(json.dumps(r))
    return subprocess.run([sys.executable, str(REPORT), d], capture_output=True, text=True)


class ReportTests(unittest.TestCase):
    def test_one_row_per_run(self):
        out = render([run_json("on", "on-1"), run_json("on", "on-2"), run_json("off", "off-1")]).stdout
        for rid in ("on-1", "on-2", "off-1"):
            self.assertEqual(len(re.findall(rf"^\| {rid} \|", out, re.M)), 1, rid)

    def test_reading_this_block(self):
        out = render([run_json("on", "on-1")]).stdout
        self.assertIn("## Reading this", out)
        for phrase in ("direction, not proof", 'not "without Collie"', "terminal sandbox",
                       "audited", "n/a", "ledger"):
            self.assertIn(phrase, out)

    def test_suite_read_count(self):
        missing = run_json("off", "off-2")
        del missing["suiteReadByAgent"]
        out = render([run_json("on", "on-1", suiteReadByAgent=True),
                      run_json("off", "off-1", suiteReadByAgent=False), missing]).stdout
        self.assertIn("read found in 1 of 2 audited runs (1 runs not audited)", out)

    def test_capped_not_in_mean(self):
        out = render([run_json("on", "on-1", minutes=10),
                      run_json("on", "on-2", status="capped", minutes=999)]).stdout
        self.assertIn("## Not scored", out)
        self.assertRegex(out, r"\| on-2 \| capped")
        summary = out.split("## Summary")[1].split("\n## ")[0]
        self.assertNotIn("999", summary)
        self.assertRegex(summary, r"\| on \| 1 \|")

    def test_n_lt_3_line(self):
        two = render([run_json("on", "on-1"), run_json("on", "on-2")]).stdout
        self.assertIn("n < 3: direction, not proof", two)
        three = render([run_json("on", f"on-{i}") for i in range(3)] +
                       [run_json("off", f"off-{i}") for i in range(3)]).stdout
        self.assertNotIn("n < 3: direction, not proof", three)

    def test_missing_field_is_na(self):
        r = run_json("on", "on-1")
        del r["tokens"]
        del r["process"]["commits"]
        del r["minutes"]
        out = render([r]).stdout
        row = next(l for l in out.splitlines() if l.startswith("| on-1 |"))
        cells = [c.strip() for c in row.strip("|").split("|")]
        self.assertEqual(cells[2], "n/a")   # minutes
        self.assertEqual(cells[8], "n/a")   # tokens total
        self.assertEqual(cells[9], "n/a")   # commits
        self.assertEqual(cells[10], "1")    # branches still shown

    def test_failed_ids_in_more_than_one_run(self):
        out = render([run_json("on", "on-1", suite={"passed": 1, "total": 3, "failedIds": ["A1", "B2"]}),
                      run_json("on", "on-2", suite={"passed": 2, "total": 3, "failedIds": ["A1"]})]).stdout
        sec = out.split("## Checks failing in more than one run")[1].split("\n## ")[0]
        self.assertIn("A1", sec)
        self.assertNotIn("B2", sec)

    def test_no_money(self):
        out = render([run_json("on", "on-1"), run_json("off", "off-1"),
                      run_json("on", "on-2", status="aborted")]).stdout
        self.assertNotIn("$", out)
        self.assertIsNone(re.search(r"price|cost|dollar|usd|brl|R\$", out, re.I))

    def test_empty_dir(self):
        d = tempfile.mkdtemp()
        p = subprocess.run([sys.executable, str(REPORT), d], capture_output=True, text=True)
        self.assertEqual(p.returncode, 1)
        self.assertIn("no runs", (p.stdout + p.stderr).lower())


if __name__ == "__main__":
    unittest.main()
