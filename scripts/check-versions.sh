#!/usr/bin/env bash
#
# Refresh versions.json with the latest patch release of every tracked branch.
#
#   ./scripts/check-versions.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSIONS="$ROOT/versions.json"

python3 - "$VERSIONS" <<'PY'
import json
import sys
import urllib.request

path = sys.argv[1]

with open(path, encoding="utf-8") as handle:
    data = json.load(handle)

request = urllib.request.Request(
    "https://www.php.net/releases/index.php?json&version=8&max=200",
    headers={"User-Agent": "php-archive/check-versions"},
)
with urllib.request.urlopen(request, timeout=60) as response:
    releases = json.load(response)


def key(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def windows_build(branch: str) -> str:
    minor = int(branch.split(".")[1])
    if minor >= 6:
        return "vs18"
    if minor >= 4:
        return "vs17"
    return "vs16"


latest: dict[str, tuple[str, str]] = {}
for version, info in releases.items():
    if not isinstance(info, dict):
        continue
    branch = ".".join(version.split(".")[:2])
    sources = info.get("source") or []
    tarball = next((s for s in sources if s.get("filename", "").endswith(".tar.gz")), None)
    if not tarball:
        continue
    if branch not in latest or key(version) > key(latest[branch][0]):
        latest[branch] = (version, tarball["sha256"])

changed = False
for entry in data["versions"]:
    branch = entry["branch"]
    if branch not in latest:
        print(f"warning: no release found for PHP {branch}", file=sys.stderr)
        continue
    version, sha256 = latest[branch]
    if entry["version"] != version or entry["sha256"] != sha256:
        print(f"{branch}: {entry['version']} -> {version}")
        entry["version"] = version
        entry["sha256"] = sha256
        changed = True
    entry["windows_build"] = windows_build(branch)

new_branches = sorted(set(latest) - {e["branch"] for e in data["versions"]})
if new_branches:
    print(f"note: newer PHP branches not tracked: {', '.join(new_branches)}", file=sys.stderr)

if not changed:
    print("versions.json is up to date")
else:
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2)
        handle.write("\n")
    print(f"updated {path}")
PY
