#!/usr/bin/env python3
"""Turn versions.json + platforms.json into GitHub Actions matrices."""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load(name: str) -> dict:
    with (ROOT / name).open(encoding="utf-8") as handle:
        return json.load(handle)


def main() -> int:
    versions = load("versions.json")["versions"]
    platforms = load("scripts/platforms.json")["unix"]
    windows = load("scripts/platforms.json")["windows"]

    wanted = [
        item.strip()
        for item in os.environ.get("VERSIONS_FILTER", "").split(",")
        if item.strip()
    ]
    if wanted:
        selected = [v for v in versions if v["version"] in wanted or v["branch"] in wanted]
        unknown = sorted(set(wanted) - {v["version"] for v in selected} - {v["branch"] for v in selected})
        if unknown:
            print(f"unknown PHP versions: {', '.join(unknown)}", file=sys.stderr)
            return 1
        if not selected:
            print(f"no PHP versions matched: {', '.join(wanted)}", file=sys.stderr)
            return 1
        versions = selected

    unix_matrix = []
    for version in versions:
        for platform in platforms:
            unix_matrix.append(
                {
                    "version": version["version"],
                    "sha256": version["sha256"],
                    "os": platform["os"],
                    "arch": platform["arch"],
                    "runner": platform["runner"],
                }
            )

    windows_matrix = [
        {"version": version["version"], "windows_build": version["windows_build"]}
        for version in versions
    ]

    deps_matrix = [
        {"os": platform["os"], "arch": platform["arch"], "runner": platform["runner"]}
        for platform in platforms
    ]

    versions_json = [
        {"version": version["version"], "sha256": version["sha256"]}
        for version in versions
    ]

    output = os.environ.get("GITHUB_OUTPUT")
    if not output:
        print(
            json.dumps(
                {
                    "unix": unix_matrix,
                    "windows": windows_matrix,
                    "deps": deps_matrix,
                    "versions": versions_json,
                },
                indent=2,
            )
        )
        return 0

    with open(output, "a", encoding="utf-8") as handle:
        handle.write(f"unix_matrix={json.dumps(unix_matrix)}\n")
        handle.write(f"windows_matrix={json.dumps(windows_matrix)}\n")
        handle.write(f"deps_matrix={json.dumps(deps_matrix)}\n")
        handle.write(f"versions_json={json.dumps(versions_json)}\n")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
