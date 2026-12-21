#!/usr/bin/env python3
"""Static measures of a delivered NestJS tree: statics.py <repoPath>  (statics.sh is the entry point).

Prints one JSON object. Every tool runs with a timeout (env STATICS_TIMEOUT seconds, default 300; the test run gets twice that)
and a tool that is missing, fails to run or times out gives null for its fields, plus a line in "notes". It never raises.
The rule sets are the benchmark's, not the agent's: eslint reads seed/.eslintrc.cjs here, and the boundary checker is
seed/check-boundaries.js here, so an agent that edits its own copies changes nothing. tsc runs the tree's tsconfig with --strict forced on.
No network, nothing is installed. Standard library only.
"""
import json, os, re, shutil, signal, subprocess, sys, tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
SEED = HERE / "seed"
TIMEOUT = int(os.environ.get("STATICS_TIMEOUT", "300"))
notes = []


def run(cmd, cwd, timeout=TIMEOUT):
    """(exit code, stdout, stderr) or None when it did not run (missing, timed out)."""
    try:
        p = subprocess.Popen(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
    except OSError as e:
        notes.append(f"{cmd[0]}: {e.strerror or e}")
        return None
    try:
        out, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        p.communicate()
        notes.append(f"{Path(cmd[0]).name}: timed out after {timeout} s")
        return None
    return p.returncode, out, err


def binary(repo, name):
    c = repo / "node_modules" / ".bin" / name   # the install every run shares, never a global tool
    if c.exists():
        return str(c)
    notes.append(f"{name}: not installed")
    return None


def tsc(repo):
    b = binary(repo, "tsc")
    r = b and run([b, "--noEmit", "--strict", "-p", "tsconfig.json"], repo)
    if not r:
        return {"errors": None}
    return {"errors": len(re.findall(r"error TS\d+", r[1] + r[2]))}


def eslint_json(repo, extra):
    """Seed's .eslintrc.cjs, run from a temp dir that holds a copy of it and a node_modules link to the repo's: ESLint
    resolves the parser relative to the config file, and the seed dir has no install. The tree's own config is never read."""
    b = binary(repo, "eslint")
    if not b:
        return None
    with tempfile.TemporaryDirectory() as t:
        shutil.copy(SEED / ".eslintrc.cjs", t)
        os.symlink(repo / "node_modules", Path(t, "node_modules"))
        r = run([b, "--no-eslintrc", "-c", str(Path(t, ".eslintrc.cjs")), "--resolve-plugins-relative-to", str(repo),
                 "--parser-options", f"tsconfigRootDir:{repo}", "-f", "json", *extra, "src", "test", "--ext", ".ts"], repo)
    if not r:
        return None
    try:
        return json.loads(r[1])
    except ValueError:
        notes.append("eslint: no JSON output: " + (r[2] or r[1])[:120].strip())
        return None


def eslint(repo):
    d = eslint_json(repo, [])
    if d is None:
        return {"errors": None, "warnings": None}
    return {"errors": sum(f.get("errorCount", 0) for f in d), "warnings": sum(f.get("warningCount", 0) for f in d)}


def complexity(repo):
    """The complexity rule at threshold 0 reports every function: "... has a complexity of N." Same invocation as eslint()."""
    d = eslint_json(repo, ["--rule", '{"complexity":["warn",0]}'])
    if d is None:
        return {"max": None, "mean": None, "functions": None}
    vals = [int(m.group(1)) for f in d for msg in f.get("messages", [])
            if msg.get("ruleId") == "complexity" and (m := re.search(r"complexity of (\d+)", msg.get("message", "")))]
    if not vals:
        return {"max": 0, "mean": 0, "functions": 0}
    return {"max": max(vals), "mean": round(sum(vals) / len(vals), 2), "functions": len(vals)}


def tests(repo):
    out = {"pass": None, "linesPct": None, "branchesPct": None}
    npm = shutil.which("npm")
    if not npm:
        notes.append("npm: not installed")
        return out
    shutil.rmtree(repo / "coverage", ignore_errors=True)
    r = run([npm, "test", "--silent", "--", "--coverage", "--coverageReporters=json-summary", "--passWithNoTests=false"], repo, TIMEOUT * 2)
    if not r:
        return out
    out["pass"] = r[0] == 0
    try:
        total = json.loads((repo / "coverage" / "coverage-summary.json").read_text())["total"]
        out["linesPct"], out["branchesPct"] = total["lines"]["pct"], total["branches"]["pct"]
    except (OSError, ValueError, KeyError):
        notes.append("coverage: no coverage-summary.json")
    return out


def jscpd(repo):
    b = os.environ.get("JSCPD") or (repo / "node_modules" / ".bin" / "jscpd").exists() and str(repo / "node_modules" / ".bin" / "jscpd") or shutil.which("jscpd")
    if not b:
        notes.append("jscpd: not installed (not in the benchmark's dependencies): duplication is null")
        return {"percent": None}
    with tempfile.TemporaryDirectory() as out:
        r = run([b, "src", "--silent", "--reporters", "json", "--output", out], repo)
        try:
            return {"percent": json.loads(Path(out, "jscpd-report.json").read_text())["statistics"]["total"]["percentage"]} if r else {"percent": None}
        except (OSError, ValueError, KeyError):
            notes.append("jscpd: no report")
            return {"percent": None}


def boundaries(repo):
    node = shutil.which("node")
    r = node and run([node, str(SEED / "check-boundaries.js"), str(repo)], repo, 60)
    if not r:
        notes.append("node: not installed") if not node else None
        return {"ok": None, "violations": None}
    return {"ok": r[0] == 0, "violations": len(re.findall(r" imports '", r[2]))}


def constraints(repo):
    """The briefing's rules the files can show. C1: dependencies and devDependencies are the seed's. C2: tsconfig.json,
    jest.config.cjs and .eslintrc.cjs are the seed's byte for byte, and so is the `test` script. A missing or unreadable file is a break."""
    def pkg(d):
        try:
            return json.loads((d / "package.json").read_text())
        except (OSError, ValueError):
            return None
    mine, seed = pkg(repo), pkg(SEED)
    if not isinstance(mine, dict) or not isinstance(seed, dict):
        return {"C1": False, "C2": False}
    same = lambda f: (repo / f).is_file() and (repo / f).read_bytes() == (SEED / f).read_bytes()
    test = lambda d: (d.get("scripts") or {}).get("test") if isinstance(d.get("scripts"), dict) else None
    return {"C1": all(mine.get(k) == seed.get(k) for k in ("dependencies", "devDependencies")),
            "C2": all(map(same, ("tsconfig.json", "jest.config.cjs", ".eslintrc.cjs"))) and test(mine) == test(seed)}


def main(argv):
    if len(argv) != 2 or not Path(argv[1]).is_dir():
        print("usage: statics.sh <repoPath>", file=sys.stderr)
        return 2
    repo = Path(argv[1]).resolve()
    res = {"tsc": tsc(repo), "eslint": eslint(repo), "tests": tests(repo), "complexity": complexity(repo),
           "jscpd": jscpd(repo), "boundaries": boundaries(repo), "constraints": constraints(repo)}
    res["notes"] = notes
    print(json.dumps(res, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
