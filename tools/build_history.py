#!/usr/bin/env python3
"""Writes distribution/build-history.json: every build of Rondelle since the first one, for the release history and
the site's build-history page (docs/VERSIONING.md). A build is the first commit on the current history whose
Resources/Info.plist carries a new CFBundleVersion; its date and the subject of that commit come from git.
Run from the repository root:  python3 tools/build_history.py"""
import json, re, subprocess

def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout

def value(plist, key):
    m = re.search(r"<key>%s</key>\s*<string>([^<]*)</string>" % key, plist)
    return m.group(1) if m else None

# Releases published on GitHub (public repository from 1.0, private before): tag → where.
RELEASED = {"0.9.6.6": "private", "0.9.7.0": "private", "0.9.7.6": "private",
            "1.0": "public", "1.0.1": "public", "1.0.2": "public", "1.0.3": "public", "1.0.5": "public",
            "1.0.6": "public", "1.0.7": "public", "1.0.8": "public", "1.1": "public", "1.1.1": "public"}
# From 1.1.4 a version can have several builds: the released one is named by its build number.
RELEASED_BUILDS = {67: "public"}

seen, builds = set(), []
for line in git("log", "--all", "--reverse", "--date-order", "--format=%H %as", "--", "Resources/Info.plist").splitlines():
    commit, date = line.split()
    plist = git("show", f"{commit}:Resources/Info.plist")
    version, build = value(plist, "CFBundleShortVersionString"), value(plist, "CFBundleVersion")
    if not (build and build.isdigit()) or int(build) in seen:
        continue
    seen.add(int(build))
    subject = git("log", "-1", "--format=%s", commit).strip()
    builds.append({"build": int(build), "version": version, "date": date,
                   "release": RELEASED_BUILDS.get(int(build)) or (RELEASED.get(version)
                              if version not in {b["version"] for b in builds} and version not in {"1.1.4"} else None),
                   "changes": subject})
builds.sort(key=lambda b: b["build"])
with open("distribution/build-history.json", "w", encoding="utf-8") as f:
    json.dump({"note": "Version as shown to users; build counts every build since the first. 'changes' is the "
               "commit subject (Italian, to be rewritten in English for the site).", "builds": builds},
              f, ensure_ascii=False, indent=1)
    f.write("\n")
print(f"{len(builds)} builds, last {builds[-1]['version']} build {builds[-1]['build']}")
