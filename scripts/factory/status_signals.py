"""Read-only daily observations. Only typed fields may reach the public status issue."""

import re

from . import capability_probes, control_failures, guardrail_report
from .factory_status import stamp
from .tick import iso, parse_time


SETUP = "Owner setup"
GUARD = "Guardrail change"
FAIL = "Repeated job failure"
PROBES = {"Owner PAT", "Factory App", "Checks App", "Copilot token", "Planner credits"}
WARNINGS = {"expiring": "Expires within 14 days", "failed": "Check failed",
            "blocked": "Credit limit reached", "unknown": "Could not verify"}
SETUP_GUIDE = "blob/main/docs/OWNER-SETUP.md"
PINNED = "All four required checks are pinned to the checks App"
CHECK_SETUP = "Verify the required checks and their App in the setup guide"
UNKNOWN = "Could not verify"
GUARD_RETRY = "Could not verify changes since "
ERRORS = (OSError, ValueError, RuntimeError, TypeError, KeyError, AttributeError)


def valid(kind, detail, path):
    if kind == SETUP:
        return path == SETUP_GUIDE and detail in {PINNED, CHECK_SETUP, UNKNOWN}
    if kind in PROBES:
        return path == SETUP_GUIDE and detail in WARNINGS.values()
    if kind in {FAIL, GUARD} and detail == UNKNOWN:
        return path == "actions"
    if kind == GUARD:
        if detail.startswith(GUARD_RETRY):
            return path == "actions" and bool(stamp(detail.removeprefix(GUARD_RETRY)))
        match = re.fullmatch(r"Merged #([1-9][0-9]{0,14}): (.+)", detail)
        return (match and path == "pull/" + match[1]
                and set(match[2].split(", ")) <= guardrail_report.CATEGORIES)
    if kind == FAIL and re.fullmatch(r"actions/runs/[1-9][0-9]{0,19}", path):
        match = re.fullmatch(r"([\w.-]+): ([\w /.-]+) \((timed_out|action_required|startup_failure|"
                             r"step-[1-9][0-9]{0,5}-exit-[1-9][0-9]{0,2})\)", detail)
        return match and match[2] in control_failures.JOBS.get(match[1], ())
    return False


def setup(api):
    rules = api.call("rules/branches/main")
    contexts = {(c["context"], c.get("integration_id")) for r in rules if r["type"] == "required_status_checks"
                for c in r["parameters"]["required_status_checks"]}
    required = {f"factory/{suffix}" for suffix in ("invariants", "privacy", "plan-scope", "review")}
    return PINNED if {(c, 6187041) for c in required} <= contexts else CHECK_SETUP


def collect(api, sweeps, since, previous):
    def read(operation, fallback):
        try:
            return operation()
        except ERRORS:
            return fallback

    now = api.now
    rows = [(SETUP, read(lambda: setup(api), UNKNOWN), SETUP_GUIDE)]
    # Other probes refresh even if a failed file inventory must retry its original window.
    guard_since = min([since] + [parse_time(detail.removeprefix(GUARD_RETRY)) for kind, detail, _ in previous
                                 if kind == GUARD and detail.startswith(GUARD_RETRY)])
    changes = read(lambda: guardrail_report.merged_changes(
        lambda method, path: api.call(path, method), guard_since, now), None)
    rows.extend([(GUARD, GUARD_RETRY + iso(guard_since), "actions")] if changes is None else [
        (GUARD, f"Merged #{n}: {category}", f"pull/{n}") for n, category in changes])
    failed = read(lambda: control_failures.signals(api, since), None)
    rows.extend([(FAIL, UNKNOWN, "actions")] if failed is None else [
        (FAIL, f"{flow}: {job} ({code})", f"actions/runs/{run}") for (flow, job, code), run in sorted(failed.items())])
    probes = read(lambda: capability_probes.check_credentials(api), {"Checks App": "unknown", "Copilot token": "unknown"})
    probes["Planner credits"] = read(lambda: capability_probes.credits(api), "unknown")
    for label, job, field in (("Owner PAT", "assign", "pat_status"), ("Factory App", "watchdog", "writer_status")):
        probes[label] = sweeps.get(job, {}).get("outputs", {}).get(field)
    rows.extend((title, WARNINGS.get(result, UNKNOWN), SETUP_GUIDE) for title, result in sorted(probes.items())
                if result != "healthy")
    return rows
