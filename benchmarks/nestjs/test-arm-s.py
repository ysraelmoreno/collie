#!/usr/bin/env python3
"""Tests for arm_s.py, with invented transcripts, ledger, poll samples and a real git repo in a temp dir."""
import hashlib, importlib.util, json, os, subprocess, tempfile, unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("arm_s", Path(__file__).with_name("arm_s.py"))
arm_s = importlib.util.module_from_spec(spec)
spec.loader.exec_module(arm_s)

SHEP = "AAAAAAAA-0000-0000-0000-000000000000"
H = [f"BBBBBBBB-0000-0000-0000-00000000000{i}" for i in range(9)]
sha8 = lambda s: hashlib.sha256(s.encode()).hexdigest()[:8]


def project_dir(projects, cwd):
    d = Path(projects) / "".join(c if c.isascii() and c.isalnum() else "-" for c in os.path.realpath(cwd))
    d.mkdir(parents=True, exist_ok=True)
    return d


def turn(cwd, session, mid, tokens=10, content=()):
    return {"cwd": cwd, "sessionId": session, "type": "assistant",
            "message": {"id": mid, "content": list(content), "usage": {"input_tokens": tokens, "output_tokens": 1}}}


def write(path, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(r) + "\n" for r in rows))


def bash(i, command):
    return {"type": "tool_use", "id": i, "name": "Bash", "input": {"command": command}}


class Transcripts(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.projects = f"{self.t}/projects"
        os.environ["CLAUDE_PROJECTS"] = self.projects
        self.run, self.pad = f"{self.t}/runs/s1", f"{self.t}/paddocks/b-s1"

    def test_every_session_under_the_run_and_the_paddock_counts_and_a_neighbour_run_does_not(self):
        wt = self.pad + "/.worktrees/auth"
        write(project_dir(self.projects, self.pad) / "shep.jsonl", [turn(self.pad, "s0", "m0")])
        write(project_dir(self.projects, self.pad) / "shep" / "subagents" / "a.jsonl", [turn(self.pad, "s0", "m1")])
        write(project_dir(self.projects, wt) / "h.jsonl", [turn(wt, "s1", "m2")])
        write(project_dir(self.projects, self.run) / "r.jsonl", [turn(self.run, "s2", "m3")])
        other = self.pad + "-b"   # run s1-b: same directory-name prefix, another run
        write(project_dir(self.projects, other) / "o.jsonl", [turn(other, "s9", "m9", 999)])
        files = arm_s.run_transcripts([self.run, self.pad])
        self.assertEqual(sorted(Path(f).name for f in files), ["a.jsonl", "h.jsonl", "r.jsonl", "shep.jsonl"])
        u = arm_s.transcript_usage.usage(files)
        self.assertEqual((u["sessions"], u["total"]), (3, 44))

    def test_size_grows_when_any_terminal_writes(self):
        wt = self.pad + "/.worktrees/auth"
        write(project_dir(self.projects, self.pad) / "shep.jsonl", [turn(self.pad, "s0", "m0")])
        before = arm_s.size([self.run, self.pad])
        write(project_dir(self.projects, wt) / "h.jsonl", [turn(wt, "s1", "m1")])
        self.assertNotEqual(arm_s.size([self.run, self.pad]), before)

    def test_typed_asks_are_counted_from_the_tool_calls(self):
        calls = [bash("t1", 'collie ask a --no-wait --objective "x" --ref contract.md'),
                 bash("t2", 'collie ask b --no-wait \\\n  --objective "y" --constraints z\ncollie ask c --objective w'),
                 bash("t3", "collie ask result"),
                 bash("t4", 'collie ask d "no envelope"'),
                 {"type": "tool_use", "id": "t5", "name": "mcp__collie__ask", "input": {"target": "e", "objective": "o"}},
                 bash("t6", "collie ask f --objective refused")]
        f = project_dir(self.projects, self.pad) / "shep.jsonl"
        rows = [turn(self.pad, "s0", "m0", content=calls), turn(self.pad, "s0", "m0", content=calls),   # one message, two lines
                {"cwd": self.pad, "type": "user",
                 "message": {"content": [{"type": "tool_result", "tool_use_id": "t6", "is_error": True}]}}]
        write(f, rows)
        self.assertEqual(arm_s.typed_asks([str(f)]), 4)   # a, b, c, e


class Helpers(unittest.TestCase):
    def test_counts_peak_and_span(self):
        samples = [(100, H[0]), (130, H[0]), (130, H[1]), (160, H[1]), (190, H[2])]
        turns = [{"terminal": sha8(SHEP), "at": 999}, {"terminal": sha8(H[1]), "at": 240.0},
                 {"terminal": sha8(H[5]), "at": 120}]   # H5 lived between two polls: only the ledger saw it
        r = arm_s.helpers(samples, turns, SHEP)
        self.assertEqual(r["helpersSummoned"], 4)
        self.assertEqual(r["peakConcurrentHelpers"], 2)
        self.assertIs(r["helperCapExceeded"], False)
        self.assertEqual(r["helperSpanMinutes"], 2.3)   # 100 s to 240 s

    def test_seven_at_once_is_flagged(self):
        r = arm_s.helpers([(100, H[i]) for i in range(7)], [], SHEP)
        self.assertEqual((r["peakConcurrentHelpers"], r["helperCapExceeded"]), (7, True))

    def test_no_helper_is_zero_not_a_span(self):
        r = arm_s.helpers([], [], SHEP)
        self.assertEqual((r["helpersSummoned"], r["peakConcurrentHelpers"], r["helperSpanMinutes"]), (0, 0, None))


class Git(unittest.TestCase):
    def test_commits_per_helper_branch_and_conflicted_merges(self):
        repo = tempfile.mkdtemp()

        def g(*a, ok=True):
            r = subprocess.run(["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@localhost", *a],
                               capture_output=True, text=True)
            if ok:
                self.assertEqual(r.returncode, 0, r.stderr)

        def commit(name, text):
            Path(repo, name).write_text(text)
            g("add", "-A")
            g("commit", "-qm", text)

        g("init", "-q", "-b", "trunk")
        commit("f", "seed")
        before = ["refs/heads/trunk"]
        g("checkout", "-qb", "collie/b-s1")
        commit("base", "foundation")
        g("checkout", "-qb", "helper/a")
        commit("f", "from a")
        g("checkout", "-qb", "helper/b", "collie/b-s1")
        commit("f", "from b")
        commit("g", "more b")
        g("checkout", "-q", "collie/b-s1")
        g("merge", "-q", "--no-ff", "--no-edit", "helper/a")
        g("merge", "-q", "--no-edit", "helper/b", ok=False)   # conflicts on f
        commit("f", "resolved")
        r = arm_s.git_facts(repo, before, own={"collie/b-s1"})
        self.assertEqual(r["helperBranchCommits"], {"helper/a": 1, "helper/b": 2})
        self.assertEqual((r["merges"], r["mergeConflicts"]), (2, 1))


class Collect(unittest.TestCase):
    def test_tokens_come_from_transcripts_and_the_ledger_total_is_beside_them(self):
        t = os.path.realpath(tempfile.mkdtemp())
        os.environ["CLAUDE_PROJECTS"] = f"{t}/projects"
        root, pad = f"{t}/root", f"{t}/pad"
        write(project_dir(f"{t}/projects", pad) / "s.jsonl", [turn(pad, "s0", "m0", 100)])
        write(Path(root) / "metrics" / "tokens.jsonl",
              [{"session": "x", "terminal": sha8(SHEP), "at": 1, "input": 5, "output": 2, "cacheRead": 0, "cacheWrite": 0}])
        write(Path(root) / "metrics" / "memory-2026-01-01.jsonl",
              [{"type": "askDelivered", "terminal": SHEP}, {"type": "askDelivered", "terminal": H[0]}])
        Path(root, "helper-samples.txt").write_text(f"100 {H[0]} a\n130 {SHEP} shepherd\n")
        r = arm_s.collect(root, t, pad, SHEP, [])
        self.assertEqual((r["tokens"]["total"], r["tokens"]["sessions"]), (101, 1))
        self.assertEqual(r["ledgerTokens"], {"total": 7, "sessions": 1})
        self.assertEqual((r["delegation"]["helpersSummoned"], r["delegation"]["asksDelivered"]), (1, 1))
        self.assertEqual(len(r["transcriptPaths"]), 1)

    def test_no_transcript_is_null_tokens_never_the_ledger(self):
        t = os.path.realpath(tempfile.mkdtemp())
        os.environ["CLAUDE_PROJECTS"] = f"{t}/projects"
        r = arm_s.collect(t, t, t, SHEP, [])
        self.assertIsNone(r["tokens"])
        self.assertIsNone(r["ledgerTokens"])


class Score(unittest.TestCase):
    """lib.sh score(): arm-s.json, when run.sh wrote it, replaces the ledger tokens with the transcripts' and adds delegation."""

    def test_result_json_of_arm_s(self):
        t = os.path.realpath(tempfile.mkdtemp())
        root, res = Path(t, "root"), Path(t, "res")
        res.mkdir()
        write(root / "metrics" / "tokens.jsonl",
              [{"session": "x", "terminal": sha8(SHEP), "input": 5, "output": 2, "cacheRead": 0, "cacheWrite": 0}])
        helper_log = Path(t, "helper.jsonl")   # outside the root and the run-repo glob: only arm-s.json names it
        helper_log.write_text("cat suite/run.sh\n")
        (res / "arm-s.json").write_text(json.dumps({
            "tokens": {"sessions": 3, "total": 500}, "ledgerTokens": {"total": 7, "sessions": 1},
            "delegation": {"helpersSummoned": 2}, "transcriptPaths": [str(helper_log)]}))
        lib = Path(__file__).parent.parent / "context-panel" / "lib.sh"
        r = subprocess.run(["sh", "-c", '. "$0"; score "$@"', str(lib), str(root), t, str(res), "S", "s-test", "done",
                            "1.0", "1", "1", SHEP], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        out = json.loads((res / "result.json").read_text())
        self.assertEqual((out["tokens"]["total"], out["tokens"]["sessions"]), (500, 3))
        self.assertIs(out["tokens"]["shepherdInLedger"], True)
        self.assertEqual(out["ledgerTokens"]["total"], 7)
        self.assertEqual(out["delegation"], {"helpersSummoned": 2})
        self.assertIs(out["suiteReadByAgent"], True)


if __name__ == "__main__":
    unittest.main()
