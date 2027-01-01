"""Pure admission and plan validation; this module does not run a workflow."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
from dataclasses import dataclass
from enum import StrEnum


_LOGIN = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?\Z")
_MAX_PLAN_BYTES = 16384
_LENSES = ("architecture", "design", "security", "test")
_SENSITIVE_OPTIONS = ("Data or privacy", "Money or billing", "Authentication or authorization")
PLAN_FAILED_LABEL = "factory:plan-failed"
PLAN_FAILED_MARKER = "<!-- factory-plan-failed:v1:"
ACTION_BOT_ID = 41898282
ROOT = Path(__file__).resolve().parents[2]
# Design fidelity (coordinator 2026-12-21, #541 drifted from #528's mockups): approved mockup → PR screenshot stem.
MOCKUP = re.compile(r"docs/design/mockups/(?!baseline/)(?:[a-z0-9][a-z0-9-]*/)?[a-z0-9][a-z0-9-]*\.png")
SHOT = re.compile(r"[a-z0-9][a-z0-9-]{0,99}")
DESIGN_SHOTS_MAX = 16


def repository():
    return os.environ["GITHUB_REPOSITORY"]


# First line of a published plan; a title may follow (#284: "Factory plan (v1): QR invite, …").
PLAN_HEADER = "Factory plan (v1)"


class PlanReason(StrEnum):
    BAD_FORM = "bad_form"
    BAD_JSON = "bad_json"
    BAD_KEYS = "bad_keys"
    BAD_FIELD = "bad_field"
    BAD_DECISION = "bad_decision"
    BAD_COMMENT = "bad_comment"
    UNVERIFIED_COMMENT = "unverified_comment"
    FIELD_TOO_LONG = "field_too_long"
    PLAN_TOO_LARGE = "plan_too_large"
    DECISION_AT_SIGN = "decision_at_sign"
    DECISION_MULTILINE = "decision_multiline"
    DECISION_TOO_LONG = "decision_too_long"
    DECISION_CONTEXT = "decision_context"
    OPTION_LABEL = "option_label"
    ISSUE_CHANGED = "issue_changed"
    SENSITIVE_NO_DECISION = "sensitive_no_decision"
    RECOMMENDATION_LETTER = "recommendation_letter"
    PLANNER_DECIDES = "planner_decides"
    DESIGN_SHOTS = "design_shots"
    BUILDER_FILES = "builder_files"
    DECIDED_SOURCE = "decided_source"
    DECIDED_LINE = "decided_line"
    VERIFICATION_ERROR = "verification_error"


# What a retry tells the planner beyond the code.
ADVICE = {PlanReason.BUILDER_FILES: (
    "builder_files: the plan had a file in backticks that the Mac builder may not change, under .github/ or scripts/factory/ or a .git* file. "
    "Take each one out. If the idea needs it, write the line By a person, with the path but no backticks"),
    PlanReason.SENSITIVE_NO_DECISION: (
    "sensitive_no_decision: a checked Money or billing box always asks. A checked Data or privacy box asks too, unless decided names the owner's "
    "comment for every privacy point"),
    PlanReason.DECIDED_SOURCE: (
    "decided_source: a point of decided has no proven decision of the owner. It needs the URL of his own unedited comment on this idea, without a quote, "
    "code, indented lines or HTML, not ending in a question. Above any Decided by factory the comment names the point itself: two longer words in both, in "
    "the point before any colon. No such comment, also if an ADR says it: leave decided out and ask him"),
    PlanReason.DECIDED_LINE: (
    "decided_line: a plan with decided needs one line, Owner decisions this plan relies on, with a named link to every comment, and an answer from "
    "plan-critic. No answer: leave decided out and ask him")}


class InvalidPlan(ValueError):
    def __init__(self, reason: PlanReason):
        self.reason = PlanReason(reason)
        super().__init__(self.reason.value)


def verify_comment(comment, issue_number):
    if (
        not isinstance(comment, dict)
        or not isinstance(comment.get("user"), dict)
        or comment["user"].get("id") != ACTION_BOT_ID
        or not isinstance(comment.get("created_at"), str)
        or comment.get("created_at") != comment.get("updated_at")
        or comment.get("issue_url") != f"https://api.github.com/repos/{repository()}/issues/{issue_number}"
    ):
        raise InvalidPlan(PlanReason.UNVERIFIED_COMMENT)


def revision(issue):
    return tuple(hashlib.sha256(issue[key].encode("utf-8")).hexdigest() for key in ("title", "body"))


def retry_context(issue_number, actor):
    return {"item_type": "issue", "event_type": "issues", "item_number": str(issue_number),
            "repo": repository(), "actor": actor, "trigger_label": "factory-plan-retry"}


def sensitive_areas(body: str) -> set[str]:
    """Checked Sensitive areas boxes of a valid idea form; InvalidPlan(BAD_FORM) otherwise."""
    if not isinstance(body, str):
        raise InvalidPlan(PlanReason.BAD_FORM)
    for heading in ("Problem", "Desired outcome", "Acceptance criteria", "Sensitive areas"):
        if len(re.findall(rf"(?m)^### {re.escape(heading)}\s*$", body)) != 1:
            raise InvalidPlan(PlanReason.BAD_FORM)
    checked = set()
    for label in _SENSITIVE_OPTIONS:
        matches = re.findall(rf"(?m)^- \[([ xX])\] {re.escape(label)}\s*$", body)
        if len(matches) != 1:
            raise InvalidPlan(PlanReason.BAD_FORM)
        if matches[0].lower() == "x":
            checked.add(label)
    return checked


def owes_question(plan, body: str) -> bool:
    """A checked owner-class box without a question for him. Money always asks. Privacy doesn't if the plan names his decisions (owner
    2026-12-31), which `decided.check` proves before the plan is published. Authentication is the factory's (owner 2026-12-22 23:50Z)."""
    areas = sensitive_areas(body)
    return not plan.decision_needed and ("Money or billing" in areas or "Data or privacy" in areas and not plan.decided)


def admitted(actor: str, author: str, allowed_logins: frozenset[str]) -> bool:
    """Check both identities against a trusted, explicitly configured allowlist."""
    if not isinstance(allowed_logins, frozenset) or not allowed_logins:
        return False
    if not all(isinstance(login, str) and _LOGIN.fullmatch(login) for login in allowed_logins):
        return False
    if not isinstance(actor, str) or not isinstance(author, str):
        return False
    if not _LOGIN.fullmatch(actor) or not _LOGIN.fullmatch(author):
        return False
    allowed = {login.casefold() for login in allowed_logins}
    return actor.casefold() in allowed and author.casefold() in allowed


def admitted_issue(actor: str, issue: dict, allowed_logins: frozenset[str]) -> bool:
    """Allowlisted actor and author; the controller App on its exact red-main idea."""
    from .canary import APP_LOGIN, main_red

    author = (issue.get("user") or {}).get("login")
    if actor == author == APP_LOGIN:
        return main_red(issue) is not None
    return admitted(actor, author, allowed_logins)


# Owner 2026-12-22 (via coordinator, narrowing 2026-12-15): ask only when it truly needs him. `product` = a brand-new
# product direction (design and UX are the factory's, ADR 0020); `reversal` = undoing an earlier owner decision. The
# factory decides everything else ("Decided by factory"). Published plans may still carry the retired `architecture`.
OWNER_DECISIONS = ("product", "privacy", "money", "health-wording", "irreversible-data", "rigor", "reversal")
LEGACY_DECISIONS = ("architecture",)
# The ask on the source issue (owner 2026-12-22: "a short description of the ask, with some context"): one-line
# question, options with a one-line tradeoff each, and 1-4 lines of context.
DECISION_WORDS, CONTEXT_WORDS, CONTEXT_LINES = 110, 90, 4


@dataclass(frozen=True)
class Plan:
    architecture: str
    design: str
    security: str
    test: str
    risk: str
    decision_needed: bool
    question: str
    options: tuple[str, ...]
    recommendation: str
    decision_class: str = ""
    # What is being built, why it needs the owner, what each option changes for people; empty unless a decision.
    context: str = ""
    # Owner 2026-12-21 (ADR 0020): UI change no merged docs/design section covers → designer rounds first.
    needs_design: bool = False
    # ((approved mockup path, PR screenshot stem), ...): the build critic compares each pair.
    design_shots: tuple[tuple[str, str], ...] = ()
    # ((privacy point, URL of the owner's comment that settles it), ...): `decided.check` proves them.
    decided: tuple[tuple[str, str], ...] = ()


def recommendation_letter(plan):
    """Resolve a published recommendation without guessing from its prose."""
    text = plan.recommendation
    labels = "ABC"[:len(plan.options)]
    prefix = re.match(r"^(?:Choose )?([ABC])(?:$|[.):](?:\s|$)|\s+[-–—]\s+)", text)
    if prefix:
        return prefix[1] if prefix[1] in labels else None
    matches = [label for label, option in zip(labels, plan.options) if option == text]
    return matches[0] if len(matches) == 1 else None


def _object(pairs: list[tuple[str, object]]) -> dict[str, object]:
    result: dict[str, object] = {}
    for key, value in pairs:
        if key in result:
            raise InvalidPlan(PlanReason.BAD_KEYS)
        result[key] = value
    return result


def _text(value: object, *, allow_empty: bool = False) -> str:
    if not isinstance(value, str):
        raise InvalidPlan(PlanReason.BAD_FIELD)
    if len(value) > 4000:
        raise InvalidPlan(PlanReason.FIELD_TOO_LONG)
    value = value.strip()
    if not value and not allow_empty:
        raise InvalidPlan(PlanReason.BAD_FIELD)
    return value


def parse_plan(raw: str) -> Plan:
    """Validate untrusted model output without treating it as authorization."""
    if not isinstance(raw, str):
        raise InvalidPlan(PlanReason.BAD_JSON)
    if len(raw.encode("utf-8", errors="surrogatepass")) > _MAX_PLAN_BYTES:
        raise InvalidPlan(PlanReason.PLAN_TOO_LARGE)
    try:
        data = json.loads(raw, object_pairs_hook=_object)
    except InvalidPlan:
        raise
    except (ValueError, RecursionError):
        raise InvalidPlan(PlanReason.BAD_JSON) from None
    keys = {*_LENSES, "risk", "decision_needed", "question", "options", "recommendation"}
    # `decision_class`, `context`, `needs_design` and `design_shots` are optional so older plans still parse;
    # check_plan requires the class and context, check_design the shots.
    optional = {"decision_class", "context", "needs_design", "design_shots", "decided"}
    if not isinstance(data, dict) or not keys <= set(data) <= keys | optional:
        raise InvalidPlan(PlanReason.BAD_KEYS)
    shots = data.get("design_shots", {})
    if (not isinstance(shots, dict) or len(shots) > DESIGN_SHOTS_MAX
            or not all(isinstance(k, str) and MOCKUP.fullmatch(k) and isinstance(v, str) and SHOT.fullmatch(v)
                       for k, v in shots.items())
            or len(set(shots.values())) != len(shots)):
        raise InvalidPlan(PlanReason.DESIGN_SHOTS)
    decided = data.get("decided", {})
    if not isinstance(decided, dict):
        raise InvalidPlan(PlanReason.BAD_FIELD)
    kind = data.get("decision_class", "")
    design = data.get("needs_design", False)
    if type(kind) is not str or len(kind) > 40 or type(design) is not bool:
        raise InvalidPlan(PlanReason.BAD_FIELD)
    context = _text(data.get("context", ""), allow_empty=True)
    lenses = {name: _text(data[name]) for name in _LENSES}
    risk = data["risk"]
    needed = data["decision_needed"]
    options = data["options"]
    if risk not in ("low", "medium", "high") or type(needed) is not bool:
        raise InvalidPlan(PlanReason.BAD_FIELD)
    if not isinstance(options, list) or len(options) > 3:
        raise InvalidPlan(PlanReason.BAD_FIELD)
    options = tuple(_text(option) for option in options)
    recommendation = _text(data["recommendation"], allow_empty=True)
    question = _text(data["question"], allow_empty=True)
    if needed and kind and kind not in OWNER_DECISIONS + LEGACY_DECISIONS:
        raise InvalidPlan(PlanReason.PLANNER_DECIDES)
    if needed:
        if decided:  # One or the other: he is asked, or he has decided.
            raise InvalidPlan(PlanReason.BAD_DECISION)
        if not question.endswith("?") or question.count("?") != 1 or not options or not recommendation:
            raise InvalidPlan(PlanReason.BAD_DECISION)
        if any("@" in value for value in (question, *options, recommendation, context)):
            raise InvalidPlan(PlanReason.DECISION_AT_SIGN)
        if any("\n" in value or "\r" in value for value in (question, *options, recommendation)):
            raise InvalidPlan(PlanReason.DECISION_MULTILINE)
        for letter, option in zip("ABC", options):
            prefix = re.match(r"^([ABC])[.:)]\s+", option)
            if prefix and prefix[1] != letter:
                raise InvalidPlan(PlanReason.OPTION_LABEL)
        if len(" ".join((question, *options, recommendation)).split()) > DECISION_WORDS:
            raise InvalidPlan(PlanReason.DECISION_TOO_LONG)
        if ("\r" in context or "<!--" in context or len(context.splitlines()) > CONTEXT_LINES
                or len(context.split()) > CONTEXT_WORDS):
            raise InvalidPlan(PlanReason.DECISION_CONTEXT)
    elif question or options or recommendation or kind or context:
        raise InvalidPlan(PlanReason.BAD_DECISION)
    return Plan(**lenses, risk=risk, decision_needed=needed, question=question, options=options,
                recommendation=recommendation, decision_class=kind, context=context, needs_design=design,
                design_shots=tuple(sorted(shots.items())),
                decided=tuple((_text(point), _text(source)) for point, source in decided.items()))


def parse_comment(body: str) -> Plan:
    """Extract the one machine-readable plan from a published comment."""
    if not isinstance(body, str) or body.count(PLAN_HEADER) != 1 or not body.startswith(PLAN_HEADER):
        raise InvalidPlan(PlanReason.BAD_COMMENT)
    for label in ("Architecture/simplicity", "Design/accessibility", "Security/privacy", "Test"):
        if len(re.findall(rf"(?m)^- \[ \] {re.escape(label)}:", body)) != 1:
            raise InvalidPlan(PlanReason.BAD_COMMENT)
    blocks = re.findall(r"```json\s*\n(.*?)\n```", body, re.DOTALL)
    if len(blocks) != 1:
        raise InvalidPlan(PlanReason.BAD_COMMENT)
    return parse_plan(blocks[0])


def critic_ran(body, small=False):
    """Fail open: a missing or unavailable plan-critic line only flags the issue. A `small` idea leaves the critic out on purpose (ADR 0015);
    the same line on any other idea is flagged. Only a plan that relies on the owner's decisions is refused without it (`decided.check`)."""
    lines = [line.strip(" \t\r*_`") for line in re.findall(r"(?m)^Critic \(plan-critic\):(.*)$", body)]
    return len(lines) == 1 and bool(re.search(r"\w", lines[0])) and not re.match(
        r"unavailable|(?:failed|skipped|timed out|error)\b(?!\s+\w)" + ("" if small else "|not run"), lines[0], re.I)


def check_plan(plan, body):
    if owes_question(plan, body):
        raise InvalidPlan(PlanReason.SENSITIVE_NO_DECISION)
    if plan.decision_needed and plan.recommendation not in tuple("ABC"[:len(plan.options)]):
        raise InvalidPlan(PlanReason.RECOMMENDATION_LETTER)
    if plan.decision_needed and plan.decision_class not in OWNER_DECISIONS:
        raise InvalidPlan(PlanReason.PLANNER_DECIDES)
    if plan.decision_needed and not plan.context:
        raise InvalidPlan(PlanReason.DECISION_CONTEXT)


def check_files(issue, body):
    """Builder changes one file it may not → its whole build is refused at the end (#838: 110 min, every proof passed). In backticks =
    the idea changes it (`assignment.PATHS`). A repair of a red `main` may name one: no Mac starts, a person does it (`assignment.failing`)."""
    from scripts.mac_builder import refused
    from .canary import red_idea

    if not red_idea(issue) and any(refused(path) for path in re.findall(r"`([^`\s]+)`", body)):
        raise InvalidPlan(PlanReason.BUILDER_FILES)


def check_design(plan, approved, required=(), root=ROOT):
    """An idea with `design:approved` maps every approved mockup (`required`, from the design receipt) and any other
    mockup it implements to a named PR screenshot; every mockup exists on main: Git's list has it, also where the checkout
    leaves the pictures out."""
    mapped = dict(plan.design_shots)
    if approved and (not mapped or not set(required) <= set(mapped)):
        raise InvalidPlan(PlanReason.DESIGN_SHOTS)
    if mapped and set(mapped) != set(subprocess.run(["git", "--literal-pathspecs", "ls-files", "-z", "--", *mapped], cwd=root,
                                                    check=True, capture_output=True, text=True).stdout.split("\0")[:-1]):
        raise InvalidPlan(PlanReason.DESIGN_SHOTS)
