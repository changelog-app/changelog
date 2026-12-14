"""Classify a complete local Git diff; this is not an approval or merge guard."""

import fnmatch
import re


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
    "tests/*",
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
