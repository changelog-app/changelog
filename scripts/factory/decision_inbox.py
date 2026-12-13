"""Publish decisions from the serialized controller; never edit a source binding."""

from datetime import datetime, timedelta, timezone
import json
import re

from scripts.factory.planner import recommendation_letter
from scripts.factory.owner_identity import is_owner, legacy_owner_logins, owner_login
from scripts.factory.watchdog import api_pages, run as _gh


INBOX_MARKER = "<!-- factory-decisions-inbox:v1 -->"
BOT_ID = 41898282


def _positive_id(value):
    if type(value) is not int or value < 1:
        raise ValueError("invalid GitHub ID")
    return value


def _bot(item):
    return item.get("user", {}).get("id") == BOT_ID


def _immutable(item):
    return bool(item.get("created_at")) and item["created_at"] == item.get("updated_at")


def _time(item, key="created_at"):
    value = datetime.fromisoformat(item[key].replace("Z", "+00:00"))
    if value.tzinfo is None:
        raise ValueError("unverified timestamp")
    return value


def _post(path, **fields):
    args = [arg for key, value in fields.items() for arg in ("-f", f"{key}={value}")]
    return json.loads(_gh("api", "--method", "POST", path, *args))


def _verified_inbox(inbox):
    if not (_bot(inbox) and inbox.get("title") == "Decisions" and inbox.get("state") == "open"
            and inbox.get("body") == INBOX_MARKER and "pull_request" not in inbox):
        raise ValueError("unverified Decisions inbox")
    _positive_id(inbox["number"])
    return inbox


def find_inbox(repo):
    """Read the identity, without creating an issue or changing its pin."""
    # REST listing avoids search-index lag after an interrupted create.
    pages = api_pages(f"repos/{repo}/issues?state=all&per_page=100")
    candidates = [i for page in pages for i in page if "pull_request" not in i and _bot(i)
                  and (i.get("body") == INBOX_MARKER or i.get("title") == "Decisions")]
    if len(candidates) > 1:
        raise ValueError("ambiguous Decisions inbox")
    return _verified_inbox(candidates[0]) if candidates else None


def ensure_inbox(repo):
    inbox = find_inbox(repo)
    if inbox is None:
        inbox = _verified_inbox(_post(f"repos/{repo}/issues", title="Decisions", body=INBOX_MARKER))
    number = str(inbox["number"])
    pinned = json.loads(_gh("issue", "view", number, "--repo", repo, "--json", "isPinned"))["isPinned"]
    if pinned is False:
        _gh("issue", "pin", number, "--repo", repo)
    elif pinned is not True:
        raise ValueError("unverified inbox pin")
    return inbox


def _link(repo, number, comment_id):
    return f"https://github.com/{repo}/issues/{_positive_id(number)}#issuecomment-{_positive_id(comment_id)}"


def source_body(repo, inbox_number, plan_id, card_id):
    return (f"Decision: {_link(repo, inbox_number, card_id)}\n\n"
            f"<!-- factory-inbox:v1:{_positive_id(plan_id)}:{inbox_number}:{card_id} -->")


def legacy_command_body(plan, plan_id, *, mention=None):
    options = "\n".join(f"{letter}. {text}" for letter, text in zip("ABC", plan.options))
    return (f"{plan.question} @{mention or owner_login()}\n\n{options}\n\nRecommendation: {plan.recommendation}\n\n"
            "Reply `/decide A`, `/decide B`, `/decide C` or `/approve`.\n\n"
            f"<!-- factory-decision:v2:{_positive_id(plan_id)} -->")


def legacy_command_matches(body, plan, plan_id):
    return any(body.rstrip("\n") == legacy_command_body(plan, plan_id, mention=login)
               for login in legacy_owner_logins())


def card_body(repo, number, plan, plan_id):
    if not plan.decision_needed:
        raise ValueError("not a decision")
    options = [
        f"{emoji} {letter}. " + re.sub(rf"^{letter}[.:)]\s+", "", text)
        for emoji, letter, text in zip(("🚀", "🎉", "❤️"), "ABC", plan.options)
    ]
    letter = recommendation_letter(plan)
    if not letter:
        raise ValueError("decision recommendation is unclear")
    return (f"{plan.question}\n\n" + "\n".join(options) + "\n👎 Hold\n😕 Question\n\n"
            f"👍 Recommendation: {letter}\n\nReact to answer. Comment if you need more.\n\n"
            f"Source: {_link(repo, number, plan_id)}\n\n<!-- factory-decision:v2:{plan_id} -->")


def find_card(repo, number, plan_id, inbox_comments):
    """Read a possible interrupted publication. Only ensure_card can verify it."""
    marker = f"<!-- factory-decision:v2:{plan_id} -->"
    source_line = f"Source: {_link(repo, number, plan_id)}"
    cards = [c for c in inbox_comments if _bot(c) and
             (marker in c["body"] or source_line in c["body"].splitlines())]
    if len(cards) > 1:
        raise ValueError("ambiguous inbox card")
    return cards[0] if cards else None


def ensure_card(repo, inbox, issue, plan, plan_id, source_comments, inbox_comments):
    number, inbox_number = issue["number"], inbox["number"]
    canonical = card_body(repo, number, plan, plan_id)
    marker = f"<!-- factory-decision:v2:{plan_id} -->"
    source_url = f"https://api.github.com/repos/{repo}/issues/{number}"
    inbox_url = f"https://api.github.com/repos/{repo}/issues/{inbox_number}"
    plans = [c for c in source_comments if c.get("id") == plan_id]
    if len(plans) != 1 or not (_bot(plans[0]) and _immutable(plans[0]) and plans[0].get("issue_url") == source_url):
        raise ValueError("unverified plan comment")
    plan_time = _time(plans[0])
    legacy = [c for c in source_comments if _bot(c) and marker in c["body"]]
    bindings = [c for c in source_comments if _bot(c) and "<!-- factory-inbox:v1:" in c["body"]]
    card = find_card(repo, number, plan_id, inbox_comments)
    if len(bindings) > 1 or (bindings and card is None):
        raise ValueError("missing or ambiguous inbox card")
    if legacy:
        brief = legacy[0]
        if not (len(legacy) == 1 and _immutable(brief) and brief.get("issue_url") == source_url
                and legacy_command_matches(brief["body"], plan, plan_id)
                and _positive_id(brief["id"]) > plan_id and _time(brief) >= plan_time):
            raise ValueError("source already has a decision brief")
        # A reply to a legacy brief must not turn into a new request.
        for c in source_comments:
            owner = is_owner(c.get("user", {}))
            reply = owner and (_time(c) >= _time(brief) or c["body"].strip() == "/reject" and _time(c) > plan_time)
            ack = _bot(c) and "<!-- factory-command-ack:" in c["body"]
            if (reply or ack) and (card is None or _time(c) <= _time(card)):
                raise ValueError("legacy decision already has a reply")
    if card is None:
        card = _post(f"repos/{repo}/issues/{inbox_number}/comments", body=canonical)
    link = source_body(repo, inbox_number, plan_id, card["id"])
    previous = legacy[0] if legacy else plans[0]
    if not (_bot(card) and card.get("issue_url") == inbox_url and card["id"] > previous["id"]
            and _time(card) >= _time(previous)):
        raise ValueError("unverified card")
    # The controller can restore a bound collapsed card when an answer disappears.
    # An unbound card can recover only the exact, unedited first write.
    collapsed = re.fullmatch(r"✅ Decided: ([ABC]) \(\d{4}-\d{2}-\d{2}\)\n\n" + re.escape(marker), card["body"])
    if not (card["body"] == canonical or bindings and collapsed and collapsed[1] in "ABC"[:len(plan.options)]):
        raise ValueError("unexpected inbox card content")
    if not bindings and not _immutable(card):
        raise ValueError("edited unbound card")
    binding = bindings[0] if bindings else _post(f"repos/{repo}/issues/{number}/comments", body=link)
    if not (_bot(binding) and _immutable(binding) and binding.get("body") == link
            and binding.get("issue_url") == source_url and _positive_id(binding["id"]) > card["id"]
            and _time(binding) >= _time(card)
            and ((_immutable(card) and not collapsed) or _time(card, "updated_at") >= _time(binding))):
        raise ValueError("unverified source binding")
    return card


def _notice(repo, inbox_number, pairs):
    links = "\n".join(f"- [#{number}]({_link(repo, inbox_number, card_id)})" for number, card_id in pairs)
    keys = ",".join(f"{number}:{card_id}" for number, card_id in pairs)
    return f"@{owner_login()} Decisions waiting for you:\n\n{links}\n\n<!-- factory-inbox-notice:v1:{keys} -->"


def notify(repo, inbox, cards, inbox_comments):
    """Notify once per waiting card; group arrivals during the oldest card's first 30 minutes."""
    number = inbox["number"]
    sent = set()
    for comment in inbox_comments:
        if not (_bot(comment) and _immutable(comment) and
                comment.get("issue_url") == f"https://api.github.com/repos/{repo}/issues/{number}"):
            continue
        marker = re.search(r"\n\n<!-- factory-inbox-notice:v1:([1-9]\d*:[1-9]\d*(?:,[1-9]\d*:[1-9]\d*)*) -->\Z",
                           comment["body"])
        if marker:
            pairs = [tuple(map(int, key.split(":"))) for key in marker[1].split(",")]
            if comment["body"] == _notice(repo, number, pairs):
                sent.update(pairs)
    pending = {(i["number"], c["id"]): (i, c) for i, c in cards if (i["number"], c["id"]) not in sent}
    if not pending:
        return
    urgent = any(any(label["name"].casefold() in {"urgent", "blocking"} for label in i["labels"])
                 for i, _ in pending.values())
    oldest = min(_time(c) for _, c in pending.values())
    if urgent or datetime.now(timezone.utc) >= oldest + timedelta(minutes=30):
        _post(f"repos/{repo}/issues/{number}/comments", body=_notice(repo, number, sorted(pending)))
