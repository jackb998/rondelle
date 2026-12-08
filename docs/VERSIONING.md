# Versions and builds

Every Rondelle has two numbers, both in `Resources/Info.plist`:

| Number | Key | Example | Where it is shown |
|---|---|---|---|
| Version | `CFBundleShortVersionString` | 1.1.4 | Everywhere: the app (About, Settings), the update check, the `.dmg` name, the GitHub tag `v1.1.4`, the App Store |
| Build | `CFBundleVersion` | 65 | Only the GitHub release history (title «Rondelle 1.1.4 · build 65») and the site's build history. Never in the app, the `.dmg` or its name |

## Rules

- **Version**: three numbers, `major.minor.patch`. A fix raises the last one (1.1.3 → 1.1.4), a set of new features
  the middle one (1.1.x → 1.2), a big change the first one.
- **Build**: one count for the whole life of the app, starting from build 1 (0.1, 2026-10-19). Every build that
  leaves the Mac (a release, a shared `.dmg`, an installed test) takes the next number, even when the version stays
  the same. A build number is never reused or lowered. «1.1.4 build 65» and «1.1.4 build 66» are two different apps.
- Raise both numbers in the same commit as the change they ship, by editing the two `<string>` lines in
  `Resources/Info.plist` (PlistBuddy also rewrites the order of the keys).
- The helpers (UpdateCheck, FeedbackSend) take both numbers from the app when it is built: nothing else to change.
- Feedback messages carry «1.1.4 (65)», so a report names the exact build.

## Build history

`python3 tools/build_history.py` writes `distribution/build-history.json`: one entry per build (number, version,
date, whether it was released on GitHub, the commit subject). It is the data for the site's build-history page;
the `changes` text comes from commit subjects and is rewritten in English before it is published.
Build 2 never existed: the count went from 0.1 (build 1) to 0.3 (build 3).
