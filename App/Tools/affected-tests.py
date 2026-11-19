#!/usr/bin/env python3
"""Which test targets a change can break: done.sh runs only those (the owner, 2026-11-19: a UI change ran all 934
tests, 87 s, for the 118 of the window's own, 1.2 s).

    print -l <changed files> | python3 Tools/affected-tests.py   # from App/

Prints one line: «all», «none», or a --filter regex for `swift test` («^(WalletTests|IhatecryptoAppTests)\\.»).
Dependencies point inward (AGENTS.md): a test target runs when its own files changed or any target it reaches through
its dependencies did. The package's own files (Package.swift, Package.resolved) run everything; files outside
Sources and Tests (scripts, docs) run none.
"""
import json
import subprocess
import sys

changed = [line.strip() for line in sys.stdin if line.strip()]
if any(p.startswith("Package.") for p in changed):
    print("all")
    sys.exit()
try:
    package = json.loads(subprocess.run(["swift", "package", "describe", "--type", "json"],
                                        capture_output=True, text=True, check=True).stdout)
except (subprocess.CalledProcessError, ValueError):
    print("all")   # can't read the graph: never skip a test because of it
    sys.exit()

targets = {t["name"]: t for t in package["targets"]}
# The longest path first: Sources/Wallet/Core before a shorter one that is its prefix.
by_path = sorted(((t["path"].rstrip("/") + "/", name) for name, t in targets.items()), key=lambda x: -len(x[0]))


def owner(path):
    return next((name for prefix, name in by_path if path.startswith(prefix)), None)


touched = {owner(p) for p in changed} - {None}
unknown = [p for p in changed if p.startswith(("Sources/", "Tests/")) and owner(p) is None]
if unknown:
    print("all")   # a file no target claims (a new folder, a moved one): run everything rather than guess
    sys.exit()


def reaches(name, seen=None):
    seen = seen if seen is not None else set()
    for dep in targets[name].get("target_dependencies") or []:
        if dep in targets and dep not in seen:
            seen.add(dep)
            reaches(dep, seen)
    return seen


tests = sorted(name for name, t in targets.items()
               if t["type"] == "test" and (name in touched or reaches(name) & touched))
print("^(" + "|".join(tests) + ")\\." if tests else "none")
