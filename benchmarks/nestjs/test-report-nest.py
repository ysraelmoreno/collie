#!/usr/bin/env python3
"""Tests for report-nest.py, with invented runs in a temp dir."""
import json, subprocess, sys, tempfile, unittest
from pathlib import Path

REPORT = Path(__file__).with_name("report-nest.py")
sys.path.insert(0, str(REPORT.parent))
import importlib.util
spec = importlib.util.spec_from_file_location("report_nest", REPORT)
rn = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rn)


def checks(**mods):
    """checks(auth=(passed, total), ...) -> suite.json"""
    cs = []
    for m, (p, t) in mods.items():
        cs += [{"id": f"{m}-{i}", "pass": i < p} for i in range(t)]
    return {"checks": cs, "passed": sum(p for p, _ in mods.values()), "total": sum(t for _, t in mods.values())}


def make(root, run_id, arm, status="done", minutes=40, tokens=1_000_000, mods=None, statics=None, attempts=None,
         process=None, extra=None):
    d = Path(root) / run_id
    d.mkdir()
    s = checks(**(mods or {"auth": (8, 10), "comments": (5, 10)}))
    r = {"arm": arm, "runId": run_id, "status": status, "minutes": minutes, "suite": {"passed": s["passed"], "total": s["total"]},
         "constraints": {"C1": True, "C2": True, "C3": False}, "tokens": {"total": tokens},
         "process": process or {"workersSpawned": 2, "workTasksTotal": 6, "workTasksDone": 5, "attemptsPerTask": [1, 2, 1, 3, 1, None]},
         "suiteReadByAgent": False}
    r.update(extra or {})
    (d / "result.json").write_text(json.dumps(r))
    (d / "suite.json").write_text(json.dumps(s))
    if statics is not False:
        (d / "statics.json").write_text(json.dumps(statics or {
            "tsc": {"errors": 3}, "eslint": {"errors": 1, "warnings": 4}, "tests": {"pass": True, "linesPct": 70.5, "branchesPct": 50},
            "complexity": {"max": 9, "mean": 2.5}, "jscpd": {"percent": None}, "boundaries": {"ok": True}}))
    if attempts:
        (d / "attempts").mkdir()
        (d / "attempts" / "w.jsonl").write_text("\n".join(json.dumps({"startedAt": a, "endedAt": b}) for a, b in attempts) + "\n")
    return d


def render(root):
    return subprocess.run([sys.executable, str(REPORT), str(root)], capture_output=True, text=True)


def row(out, name):
    for l in out.splitlines():
        if l.startswith(f"| {name} |"):
            return [c.strip() for c in l.strip("|").split("|")][1:]
    raise AssertionError(f"no row {name!r} in\n{out}")


class Report(unittest.TestCase):
    def test_concurrency_minutes(self):
        iv = [(0, 600), (300, 900), (600, 1200)]   # seconds: [0,10], [5,15], [10,20] min
        self.assertEqual(rn.concurrent_minutes(iv), 10.0)   # 5-10 and 10-15 overlap
        self.assertEqual(rn.concurrent_minutes([(0, 600), (600, 1200)]), 0.0)   # back to back is not concurrent
        self.assertEqual(rn.concurrent_minutes([(0, 1200), (0, 1200), (0, 1200)]), 20.0)
        self.assertEqual(rn.concurrent_minutes([]), 0.0)

    def test_when_accepts_the_daemon_format(self):
        self.assertEqual(rn.when("2026-01-01T00:00:00Z"), rn.when("2026-01-01T00:00:00.000000+00:00"))
        self.assertAlmostEqual(rn.when("2026-01-01T00:00:00.123456789Z") - rn.when("2026-01-01T00:00:00Z"), 0.123456, places=4)
        self.assertIsNone(rn.when("not a date"))

    def test_two_phase_runs_get_a_column_per_phase_and_leave_the_others_alone(self):
        d = tempfile.mkdtemp()
        make(d, "c1", "C", minutes=60, tokens=900_000)
        before = render(d).stdout

        def phase(minutes, tokens, compactions):
            return {"status": "done", "minutes": minutes, "tokens": {"total": tokens, "sessions": 1},
                    "suite": {"passed": 5, "total": 6, "regression": {"passed": 3, "total": 3}, "new": None,
                              "tenancy": {"passed": 2, "total": 3}},
                    "contextEvents": {"compactions": compactions, "mainSessions": 1}}
        make(d, "v2c", "C", minutes=30, tokens=300,
             extra={"phase1": phase(10, 100, 0), "phase2": phase(20, 200, 2), "total": phase(30, 300, 2)})
        out = render(d).stdout
        self.assertTrue(out.startswith(before.rstrip("\n")), out)   # the one-phase tables did not move
        self.assertIn("| measure | arm C phase1 | arm C phase2 | arm C total |", out)
        v2 = out[out.index("## Two phases"):]
        self.assertEqual(row(v2, "tokens total"), ["100", "200", "300"])
        self.assertEqual(row(v2, "suite tenancy"), ["2 of 3"] * 3)
        self.assertEqual(row(v2, "compactions (contextEvents, main session)"), ["0", "2", "2"])
        self.assertNotIn("| suite new |", v2)

    def test_columns_side_by_side_and_values(self):
        d = tempfile.mkdtemp()
        make(d, "a1", "A", minutes=40, tokens=2_000_000,
             attempts=[("2026-01-01T00:00:00Z", "2026-01-01T00:10:00Z"), ("2026-01-01T00:05:00Z", "2026-01-01T00:15:00Z")])
        make(d, "c1", "C", minutes=60, tokens=900_000, process={"workersSpawned": 0}, statics=False)
        r = render(d)
        self.assertEqual(r.returncode, 0, r.stderr)
        out = r.stdout
        self.assertIn("| measure | arm A | arm C |", out)
        self.assertEqual(row(out, "wall minutes"), ["40", "60"])
        self.assertEqual(row(out, "tokens total"), ["2000000", "900000"])
        self.assertEqual(row(out, "tokens per passed check"), ["153846", "69231"])   # 2 M / 13 and 0.9 M / 13
        self.assertEqual(row(out, "workers"), ["2", "0"])
        self.assertEqual(row(out, "tasks"), ["6", "n/a"])
        self.assertEqual(row(out, "tasks done"), ["5", "n/a"])
        self.assertEqual(row(out, "attempts"), ["8", "n/a"])
        self.assertEqual(row(out, "retries (attempts above 1)"), ["3", "n/a"])
        self.assertEqual(row(out, "real concurrency (min with 2+ attempts)"), ["5", "n/a"])
        self.assertEqual(row(out, "tsc errors"), ["3", "n/a"])
        self.assertEqual(row(out, "complexity max"), ["9", "n/a"])
        self.assertEqual(row(out, "duplication %"), ["n/a", "n/a"])   # null stays n/a, never 0
        self.assertEqual(row(out, "auth"), ["8 of 10", "8 of 10"])
        self.assertEqual(row(out, "tasks"), ["6", "n/a"])
        self.assertEqual(row(out, "constraint C3"), ["0", "0"])

    def test_min_median_max_over_runs(self):
        d = tempfile.mkdtemp()
        for i, m in enumerate((30, 50, 40)):
            make(d, f"a{i}", "A", minutes=m, mods={"auth": (i + 5, 10)})
        out = render(d).stdout
        self.assertEqual(row(out, "wall minutes"), ["30 / 40 / 50 (n=3)"])
        self.assertEqual(row(out, "auth"), ["5 / 6 / 7 (n=3) of 10"])
        self.assertEqual(row(out, "runs scored"), ["3"])

    def test_aborted_is_left_out_and_capped_is_in(self):
        d = tempfile.mkdtemp()
        make(d, "a1", "A", status="capped")
        make(d, "a2", "A", status="aborted", minutes=999)
        out = render(d).stdout
        self.assertEqual(row(out, "runs scored"), ["1"])
        self.assertEqual(row(out, "status"), ["capped 1"])
        self.assertIn("Not scored: a2 (aborted)", out)

    def test_delegation_not_tested_is_flagged(self):
        d = tempfile.mkdtemp()
        make(d, "a1", "A")   # no attempts dir: concurrency n/a, counts as under 1 minute
        make(d, "a2", "A", attempts=[("2026-01-01T00:00:00Z", "2026-01-01T00:10:00Z"), ("2026-01-01T00:00:00Z", "2026-01-01T00:10:00Z")])
        out = render(d).stdout
        self.assertIn("Delegation was not tested (under 1 minute of real concurrency) in: a1.", out)
        make(Path(tempfile.mkdtemp()), "x", "C")
        d2 = tempfile.mkdtemp(); make(d2, "c1", "C")
        self.assertIn("in: none.", render(d2).stdout)   # arm C is never flagged

    def test_arm_c_audit_row(self):
        d = tempfile.mkdtemp()
        run = make(d, "c1", "C")
        (run / "arm-c-audit.json").write_text(json.dumps({"collieMentions": 0}))
        self.assertEqual(row(render(d).stdout, "Collie mentions in the transcript"), ["0"])

    def test_arm_s_sits_beside_a_and_c_with_its_delegation_rows(self):
        d = tempfile.mkdtemp()
        make(d, "a1", "A")
        make(d, "c1", "C", process={"workersSpawned": 0})
        make(d, "s1", "S", tokens=800_000, process={"workersSpawned": 4}, extra={
            "ledgerTokens": {"total": 790_000, "sessions": 5},
            "delegation": {"helpersSummoned": 4, "peakConcurrentHelpers": 3, "helperCapExceeded": False, "helperSpanMinutes": 21.5,
                           "asksTyped": 4, "asksDelivered": 5, "helperBranchCommits": {"helper/a": 3, "helper/b": 2},
                           "merges": 2, "mergeConflicts": 1}})
        out = render(d).stdout
        self.assertIn("| measure | arm A | arm C | arm S |", out)
        self.assertEqual(row(out, "tokens total"), ["1000000", "1000000", "800000"])
        for name, want in (("helpers summoned", "4"), ("peak concurrent helpers", "3"), ("cap of 6 exceeded (1 = yes)", "0"),
                           ("first summon to last helper end (min)", "21.5"), ("typed asks sent", "4"),
                           ("asks delivered to helpers", "5"), ("helper branches", "2"), ("commits on helper branches", "5"),
                           ("merges", "2"), ("merges with conflicts", "1"), ("tokens total, daemon ledger", "790000")):
            self.assertEqual(row(out, name), ["n/a", "n/a", want], name)
        self.assertIn("Arm S had fewer than 2 helpers at once in: none.", out)

    def test_an_arm_s_run_that_never_had_two_helpers_is_flagged(self):
        d = tempfile.mkdtemp()
        make(d, "s1", "S", extra={"delegation": {"helpersSummoned": 1, "peakConcurrentHelpers": 1}})
        self.assertIn("Arm S had fewer than 2 helpers at once in: s1.", render(d).stdout)

    def test_without_arm_s_nothing_of_it_is_printed(self):
        d = tempfile.mkdtemp()
        make(d, "a1", "A")
        out = render(d).stdout
        self.assertNotIn("Arm S", out)
        self.assertNotIn("helpers summoned", out)

    def test_no_money_and_no_composite(self):
        d = tempfile.mkdtemp()
        make(d, "a1", "A")
        low = render(d).stdout.lower().replace("no money, no composite score", "")
        for word in ("$", "usd", "price", "dollar", "composite", "overall score"):
            self.assertNotIn(word, low)

    def test_empty_dir_fails_cleanly(self):
        r = render(tempfile.mkdtemp())
        self.assertEqual(r.returncode, 1)
        self.assertIn("no runs found", r.stderr)


if __name__ == "__main__":
    unittest.main()
