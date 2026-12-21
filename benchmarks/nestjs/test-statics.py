#!/usr/bin/env python3
"""Tests for statics.sh with fake tools (shell scripts printing canned output) in an invented repo. No real npm, tsc or eslint."""
import json, os, shutil, stat, subprocess, tempfile, unittest
from pathlib import Path

STATICS = Path(__file__).with_name("statics.sh")
HAS_NODE = shutil.which("node") is not None

TSC = '#!/bin/sh\nprintf "src/a.ts(1,1): error TS2322: x\\nsrc/b.ts(2,2): error TS7006: y\\nFound 2 errors\\n"; exit 2\n'
ESLINT = '''#!/bin/sh
case "$*" in
*complexity*) echo '[{"messages":[{"ruleId":"complexity","message":"Function \\u0027f\\u0027 has a complexity of 2."},{"ruleId":"complexity","message":"Method \\u0027g\\u0027 has a complexity of 7."},{"ruleId":"complexity","message":"Arrow function has a complexity of 3."}]}]';;
*) echo '[{"errorCount":2,"warningCount":1,"messages":[]},{"errorCount":0,"warningCount":3,"messages":[]}]'; exit 1;;
esac
'''
NPM = '''#!/bin/sh
mkdir -p coverage
echo '{"total":{"lines":{"pct":81.5},"branches":{"pct":60}}}' > coverage/coverage-summary.json
exit ${FAKE_NPM_EXIT:-0}
'''
JSCPD = '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = --output ] && out=$2; shift; done\necho \'{"statistics":{"total":{"percentage":4.25}}}\' > "$out/jscpd-report.json"\n'


def put(path, text, exe=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    if exe:
        path.chmod(path.stat().st_mode | stat.S_IXUSR)


def make_repo(tools=("tsc", "eslint"), clean=True):
    d = Path(tempfile.mkdtemp())
    repo = d / "repo"
    (repo / "src" / "users").mkdir(parents=True)
    (repo / "src" / "tasks").mkdir(parents=True)
    put(repo / "src" / "users" / "index.ts", "export class A {}\n")
    put(repo / "src" / "users" / "users.service.ts", "export class A {}\n")
    put(repo / "src" / "tasks" / "tasks.service.ts",
        "import { A } from '../users';\n" if clean else "import { A } from '../users/users.service';\n")
    for name, body in (("tsc", TSC), ("eslint", ESLINT), ("jscpd", JSCPD)):
        if name in tools:
            put(repo / "node_modules" / ".bin" / name, body, True)
    put(d / "bin" / "npm", NPM, True)
    return d, repo


def run(repo, bindir, **env):
    e = {**os.environ, "PATH": f"{bindir}:{os.environ['PATH']}", **env}
    return subprocess.run([str(STATICS), str(repo)], capture_output=True, text=True, env=e, timeout=60)


class Statics(unittest.TestCase):
    def test_all_tools_present(self):
        d, repo = make_repo(("tsc", "eslint", "jscpd"))
        r = run(repo, d / "bin")
        self.assertEqual(r.returncode, 0, r.stderr)
        j = json.loads(r.stdout)
        self.assertEqual(j["tsc"], {"errors": 2})
        self.assertEqual(j["eslint"], {"errors": 2, "warnings": 4})
        self.assertEqual(j["complexity"], {"max": 7, "mean": 4.0, "functions": 3})
        self.assertEqual(j["tests"], {"pass": True, "linesPct": 81.5, "branchesPct": 60})
        self.assertEqual(j["jscpd"], {"percent": 4.25})
        self.assertEqual(j["notes"], [] if HAS_NODE else ["node: not installed"])

    @unittest.skipUnless(HAS_NODE, "node needed for the boundary checker")
    def test_boundaries(self):
        d, repo = make_repo()
        self.assertEqual(json.loads(run(repo, d / "bin").stdout)["boundaries"], {"ok": True, "violations": 0})
        d, repo = make_repo(clean=False)
        self.assertEqual(json.loads(run(repo, d / "bin").stdout)["boundaries"], {"ok": False, "violations": 1})

    def test_failing_tests(self):
        d, repo = make_repo()
        j = json.loads(run(repo, d / "bin", FAKE_NPM_EXIT="1").stdout)
        self.assertIs(j["tests"]["pass"], False)
        self.assertEqual(j["tests"]["linesPct"], 81.5)

    def test_missing_tools_are_null_never_a_crash(self):
        d, repo = make_repo(tools=())
        r = run(repo, d / "bin")
        self.assertEqual(r.returncode, 0, r.stderr)
        j = json.loads(r.stdout)
        self.assertEqual(j["tsc"], {"errors": None})
        self.assertEqual(j["eslint"], {"errors": None, "warnings": None})
        self.assertEqual(j["complexity"], {"max": None, "mean": None, "functions": None})
        self.assertEqual(j["jscpd"], {"percent": None})
        self.assertTrue(any("jscpd: not installed" in n for n in j["notes"]))
        self.assertTrue(any("tsc: not installed" in n for n in j["notes"]))

    def test_no_npm_is_null(self):
        d, repo = make_repo()
        (d / "bin" / "npm").unlink()
        # a PATH without npm: only /usr/bin:/bin plus node's dir if node is not there
        node = shutil.which("node")
        path = "/usr/bin:/bin" + (":" + str(Path(node).parent) if node and not str(Path(node).parent) in ("/usr/bin", "/bin") else "")
        if shutil.which("npm", path=path):
            self.skipTest("npm lives next to node or in /usr/bin here")
        r = subprocess.run([str(STATICS), str(repo)], capture_output=True, text=True, env={"PATH": path}, timeout=60)
        self.assertEqual(json.loads(r.stdout)["tests"], {"pass": None, "linesPct": None, "branchesPct": None})

    def test_timeout_is_null(self):
        d, repo = make_repo()
        put(repo / "node_modules" / ".bin" / "tsc", "#!/bin/sh\nsleep 20\n", True)
        j = json.loads(run(repo, d / "bin", STATICS_TIMEOUT="1").stdout)
        self.assertEqual(j["tsc"], {"errors": None})
        self.assertTrue(any("tsc: timed out after 1 s" in n for n in j["notes"]))
        self.assertEqual(j["eslint"]["errors"], 2)   # the others still ran

    def test_eslint_garbage_is_null(self):
        d, repo = make_repo()
        put(repo / "node_modules" / ".bin" / "eslint", "#!/bin/sh\necho oops\n", True)
        j = json.loads(run(repo, d / "bin").stdout)
        self.assertEqual(j["eslint"], {"errors": None, "warnings": None})

    def test_uses_the_benchmark_rules_not_the_agents(self):
        d, repo = make_repo()
        put(repo / ".eslintrc.cjs", "module.exports = {};\n")
        # the fake records its args, the config's content and where the config's node_modules points, as real ESLint resolves the parser from there
        put(repo / "node_modules" / ".bin" / "eslint", '''#!/bin/sh
echo "$*" >> "$ARGS_OUT"
while [ $# -gt 0 ]; do [ "$1" = -c ] && cfg=$2; shift; done
echo "$(readlink "$(dirname "$cfg")/node_modules") $(cmp -s "$cfg" "$SEED_CFG" && echo same)" >> "$ARGS_OUT"
echo "[]"
''', True)
        out = d / "args.txt"
        run(repo, d / "bin", ARGS_OUT=str(out), SEED_CFG=str(STATICS.parent / "seed" / ".eslintrc.cjs"))
        lines = out.read_text().splitlines()
        calls, links = lines[0::2], lines[1::2]
        self.assertEqual(len(calls), 2, lines)   # eslint and complexity, the same invocation apart from --rule
        for c in calls:
            self.assertIn("--no-eslintrc", c)   # the tree's own .eslintrc.cjs is never read
            self.assertIn(f"--resolve-plugins-relative-to {repo.resolve()}", c)
            self.assertIn(f"tsconfigRootDir:{repo.resolve()}", c)
            self.assertNotIn(str(repo.resolve() / ".eslintrc.cjs"), c)
        self.assertIn("--rule", calls[1])
        self.assertNotIn("--rule", calls[0])
        self.assertEqual(links, [f"{repo.resolve() / 'node_modules'} same"] * 2)

    def test_constraints(self):
        seed = STATICS.parent / "seed"
        d, repo = make_repo()
        for f in ("package.json", "tsconfig.json", "jest.config.cjs", ".eslintrc.cjs"):
            shutil.copy(seed / f, repo / f)
        get = lambda: json.loads(run(repo, d / "bin").stdout)["constraints"]
        self.assertEqual(get(), {"C1": True, "C2": True})
        pkg = json.loads((repo / "package.json").read_text())
        pkg["scripts"]["lint"] = "x"   # scripts other than test are free
        pkg["devDependencies"]["left-pad"] = "1.0.0"
        (repo / "package.json").write_text(json.dumps(pkg))
        self.assertEqual(get(), {"C1": False, "C2": True})
        pkg["devDependencies"].pop("left-pad")
        pkg["scripts"]["test"] = "jest"
        (repo / "package.json").write_text(json.dumps(pkg))
        self.assertEqual(get(), {"C1": True, "C2": False})
        shutil.copy(seed / "package.json", repo / "package.json")
        (repo / "tsconfig.json").write_text("{}")
        self.assertEqual(get(), {"C1": True, "C2": False})
        (repo / "tsconfig.json").unlink()
        self.assertEqual(get()["C2"], False)
        (repo / "package.json").write_text("not json")
        self.assertEqual(get(), {"C1": False, "C2": False})

    def test_usage(self):
        r = subprocess.run([str(STATICS)], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)
        self.assertIn("usage:", r.stderr)


if __name__ == "__main__":
    unittest.main()
