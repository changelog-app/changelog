"""Classify a complete local Git diff; this is not an approval or merge guard."""

import fnmatch
import json
import re
import subprocess
import sys


_SHA = re.compile(r"(?:[0-9a-f]{40}|[0-9a-f]{64})\Z")
_CONTROL = (
    ".github/*",
    ".github/factory*",
    ".github/github-app*",
    ".github/actionlint.yaml",
    ".github/codeowners",
    ".github/rulesets/*",
    "config/factory/*",
    "factory.json",
    "*/factory.json",
    "factory.yml",
    "*/factory.yml",
    "factory.yaml",
    "*/factory.yaml",
    ".gitleaks*",
    ".swiftlint*",
    "codeowners",
    "scripts/*",
    "tests/factory_fixtures.py",
    "tests/test_agent_checks.py",
    "tests/test_assignment_isolation.py",
    "tests/test_diff_inventory.py",
    "tests/test_decision_reactions.py",
    "tests/test_canary_probe.py",
    "tests/test_capability_probes.py",
    "tests/test_ci_concurrency.py",
    "tests/test_command_acks.py",
    "tests/test_auto_merge_workflow.py",
    "tests/test_decisions.py",
    "tests/test_factory_assignment.py",
    "tests/test_grant.py",
    "tests/test_guardrail_report.py",
    "tests/test_control_failures.py",
    "tests/test_metrics.py",
    "tests/test_merge_candidate.py",
    "tests/test_major_session.py",
    "tests/test_planner.py",
    "tests/test_privacy.py",
    "tests/test_repo_settings.py",
    "tests/test_retro.py",
    "tests/test_runner_recovery.py",
    "tests/test_session_recovery.py",
    "tests/test_smoke*.py",
    "tests/test_sweep_transport.py",
    "tests/test_tick.py",
    "tests/test_tick_workflow.py",
    "tests/test_trusted_*.py",
    "tests/test_watchdog.py",
    "tests/test_watchdog_nudge.py",
    "tests/workflow_invariants_test.rb",
)
_SENSITIVE = (
    ".github/*",
    "agents.md",
    "*entitlements*",
    "*.xcprivacy",
    "privacy-keys*",
    "*/privacy-keys*",
    "*signing*",
    "*fastlane*",
    "*firestore*",
    "*firebase*",
    "*.rules",
    "*auth*config*",
    "*migration*",
    "*ruleset*",
    "*swiftlint*",
    "*swift-format*",
    "*actionlint*",
    "*gitleaks*",
    "*zizmor*",
    "*.p8",
    "*.p12",
    "*.mobileprovision",
    ".editorconfig",
    "*/.editorconfig",
    "package.swift",
    "*/package.swift",
    "package.resolved",
    "*/package.resolved",
    "package.json",
    "*/package.json",
    "package-lock.json",
    "*/package-lock.json",
    "yarn.lock",
    "*/yarn.lock",
    "pnpm-lock.yaml",
    "*/pnpm-lock.yaml",
    "gemfile*",
    "*/gemfile*",
    "podfile*",
    "*/podfile*",
    "requirements*.txt",
    "*/requirements*.txt",
    "pyproject.toml",
    "*/pyproject.toml",
    "go.mod",
    "*/go.mod",
    "go.sum",
    "*/go.sum",
    "cargo.toml",
    "*/cargo.toml",
    "cargo.lock",
    "*/cargo.lock",
    "project.yml",
    "*/project.yml",
)
_BOUNDARY = ("packages/core/sources/*", "packages/core/package.swift")
_SWIFT_SHADOW_INPUTS = (
    "app/*",
    "packages/*",
    ".github/codeql*",
    ".github/workflows/codeql-swift-shadow.yml",
    ".github/workflows/ci-ios.yml",
)
_SWIFT_SHADOW_INPUT_NAMES = (
    "*.swift",
    "package.resolved",
    "project.yml",
    "project.yaml",
    "*xcodegen*.yml",
    "*xcodegen*.yaml",
    "*.xcconfig",
    ".swift-version",
    ".xcode-version",
    ".tool-versions",
    "codeql*.yml",
    "codeql*.yaml",
)
_SWIFT_SHADOW_UNRELATED = (
    "docs/*.md",
    "readme.md",
    "agents.md",
    "security.md",
    "scripts/factory/*.py",
    "scripts/factory/*.rb",
    "tests/*.py",
    "tests/*.rb",
    ".github/workflows/*.yml",
    ".github/workflows/*.yaml",
    ".github/workflows/*.md",
)


def _matches(path, patterns):
    return any(fnmatch.fnmatchcase(path.lower(), pattern) for pattern in patterns)


def _test_file(path):
    parts = path.lower().split("/")
    name = parts[-1]
    return (
        "tests" in parts
        or name.startswith("test_")
        or name.endswith(("test.swift", "tests.swift", "_test.py"))
        or ".test." in name
    )


def classify(changes):
    """Include deleted paths and both sides of renames supplied by --no-renames."""
    control = any(_matches(path, _CONTROL) for _, path in changes)
    sensitive = any(
        _matches(path, _SENSITIVE) or (_test_file(path) and status != "A")
        for status, path in changes
    )
    boundary = any(_matches(path, _BOUNDARY) for _, path in changes)
    documented = any(
        status in ("A", "M")
        and (
            path.lower() == "docs/architecture.md"
            or re.fullmatch(r"docs/decisions/\d+[^/]*\.md", path.lower()) is not None
        )
        for status, path in changes
    )
    return {
        "control_plane": control,
        "sensitive": sensitive or control or boundary,
        "architecture_update_required": boundary and not documented,
    }


def _git(*args):
    return subprocess.run(
        ["git", *args], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE
    ).stdout


def swift_shadow_needed(changes):
    """Skip only known non-inputs; build inputs take precedence."""
    return any(
        status == "T"
        or _matches(path, _SWIFT_SHADOW_INPUTS)
        or _matches(path.rsplit("/", 1)[-1], _SWIFT_SHADOW_INPUT_NAMES)
        or not _matches(path, _SWIFT_SHADOW_UNRELATED)
        for status, path in changes
    )


def read_changes(args):
    if len(args) != 2 or not all(_SHA.fullmatch(sha) for sha in args):
        raise ValueError("Expected complete base and head commit IDs.")
    for sha in args:
        _git("cat-file", "-e", sha + "^{commit}")
    raw = _git("diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--name-status", "-z", *args, "--")
    entries = raw.split(b"\0")
    if entries.pop() != b"" or len(entries) % 2:
        raise ValueError("Unable to read a complete diff.")
    changes = []
    for status, path in zip(entries[::2], entries[1::2]):
        if status not in (b"A", b"M", b"D", b"T") or not path:
            raise ValueError("Unexpected diff entry.")
        changes.append((status.decode("ascii"), path.decode("utf-8", errors="surrogateescape")))
    return changes


def main(args):
    if args[:1] == ["--swift-shadow"]:
        print("run" if swift_shadow_needed(read_changes(args[1:])) else "skip")
    else:
        print(json.dumps(classify(read_changes(args))))


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (ValueError, subprocess.CalledProcessError):
        print("Unable to classify the complete diff.", file=sys.stderr)
        sys.exit(1)
