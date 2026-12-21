#!/usr/bin/env python3
"""Tests for transcript_usage.py with invented transcripts under a fake CLAUDE_PROJECTS. No real claude."""
import json, os, subprocess, tempfile, unittest
from pathlib import Path

TOOL = Path(__file__).with_name("transcript_usage.py")


def line(mid, sess, i=1, o=2, r=3, w=4):
    return json.dumps({"sessionId": sess, "type": "assistant", "message": {"id": mid, "content": "SECRET TEXT",
                       "usage": {"input_tokens": i, "output_tokens": o, "cache_read_input_tokens": r, "cache_creation_input_tokens": w}}})


def run(repo, projects):
    r = subprocess.run(["python3", "-I", str(TOOL), str(repo)], capture_output=True, text=True, env={**os.environ, "CLAUDE_PROJECTS": str(projects)})
    return r


class Usage(unittest.TestCase):
    def setUp(self):
        self.d = Path(tempfile.mkdtemp())
        self.repo = (self.d / "my.repo" / "run_1").resolve()
        self.repo.mkdir(parents=True)
        enc = "".join(c if c.isalnum() else "-" for c in str(self.repo))
        self.proj = self.d / "projects" / enc
        self.proj.mkdir(parents=True)

    def test_ledger_formula_dedup_and_sessions(self):
        # a message written once per content block counts once; a subagent file counts; the sum is input+output+cacheRead+cacheWrite
        (self.proj / "s1.jsonl").write_text("\n".join([line("m1", "s1"), line("m1", "s1"), line("m2", "s1", 10, 20, 30, 40), "not json", '{"x":1}']))
        (self.proj / "s1" / "subagents").mkdir(parents=True)
        (self.proj / "s1" / "subagents" / "a.jsonl").write_text(line("m3", "s1", 100, 0, 0, 0))
        (self.proj / "s2.jsonl").write_text(line("m4", "s2", 0, 5, 0, 0))
        j = json.loads(run(self.repo, self.d / "projects").stdout)
        self.assertEqual(j["transcriptFiles"], 3)
        self.assertEqual(j["tokens"], {"sessions": 2, "turns": 4, "total": 10 + 100 + 100 + 5, "input": 111, "output": 27, "cacheRead": 33, "cacheWrite": 44})

    def test_no_transcripts_is_null_not_zero(self):
        other = self.d / "other"
        other.mkdir()
        j = json.loads(run(other, self.d / "projects").stdout)
        self.assertEqual(j, {"transcriptFiles": 0, "tokens": None})

    def test_never_prints_content(self):
        (self.proj / "s1.jsonl").write_text(line("m1", "s1"))
        self.assertNotIn("SECRET", run(self.repo, self.d / "projects").stdout)

    def test_usage_error(self):
        self.assertNotEqual(subprocess.run(["python3", "-I", str(TOOL)], capture_output=True).returncode, 0)


if __name__ == "__main__":
    unittest.main()
