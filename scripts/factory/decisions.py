"""Owner decisions: one emoji card per plan on #79, one receipt on the source issue.

Owner reacts on the card. The controller records the latest settled owner choice
once, collapses the card and flips labels. No commands, acks or inbox discovery.
"""

from datetime import datetime, timezone
import json
import os
import re
import sys

from scripts.factory import parking
from scripts.factory.owner_identity import is_owner, owner_login
from scripts.factory.planner import parse_comment, recommendation_letter
from scripts.factory.watchdog import BOT_ID, api, metric, run, write_json


INBOX = 79
EMOJI = {"rocket": "A", "hooray": "B", "heart": "C", "+1": "recommendation"}
HOLDS = {"factory:halt", "factory:rejected"}
RECEIPT = re.compile(r"Recorded your choice: ([ABC]) \((\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)\)\.\n\n"
                     r"<!-- factory-answer:v1:([1-9]\d*):([1-9]\d*):(?:reaction|source|inbox):[1-9]\d*:\1 -->")


def timestamp(value):
    if not isinstance(value, str):
        raise ValueError("invalid timestamp")
    when = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if when.tzinfo is None:
        raise ValueError("missing timezone")
    return when


def bot(comment):
    return (comment.get("user") or {}).get("id") == BOT_ID


def owner(comment):
    return is_owner(comment.get("user") or {})


def immutable(comment):
    return isinstance(comment.get("created_at"), str) and comment["created_at"] == comment.get("updated_at")


def positive(value):
    if type(value) is not int or value <= 0:
        raise ValueError("invalid GitHub id")
    return value


def comments(repo, number):
    rows = api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
    if any(c.get("issue_url") != f"https://api.github.com/repos/{repo}/issues/{number}" for c in rows):
        raise ValueError("misbound issue comment")
    return rows


def verified_plan(repo, number, entries):
    plans = [c for c in entries if bot(c) and "Factory plan (v1)" in c["body"]]
    if len(plans) != 1:
        raise ValueError("ambiguous plan")
    entry = plans[0]
    if (not immutable(entry) or entry["issue_url"] != f"https://api.github.com/repos/{repo}/issues/{number}"
            or entry["body"].splitlines()[0] != "Factory plan (v1)"):
        raise ValueError("invalid source plan")
    positive(entry.get("id"))
    return parse_comment(entry["body"]), entry


def marker(plan_id):
    return f"<!-- factory-decision:v2:{plan_id} -->"


def card_body(repo, number, plan, plan_id):
    letter = recommendation_letter(plan)
    if not plan.decision_needed or not letter:
        raise ValueError("decision recommendation is unclear")
    options = "\n".join(f"{emoji} {letter_}. " + re.sub(rf"^{letter_}[.:)]\s+", "", text)
                        for emoji, letter_, text in zip(("🚀", "🎉", "❤️"), "ABC", plan.options))
    return (f"@{owner_login()} {plan.question}\n\n{options}\n👍 Recommendation: {letter}\n\nReact to answer.\n\n"
            f"Source: https://github.com/{repo}/issues/{number}#issuecomment-{plan_id}\n\n{marker(plan_id)}")


def collapsed(choice, when, plan_id):
    return f"✅ Decided: {choice} ({when.astimezone(timezone.utc).date()})\n\n{marker(plan_id)}"


def receipt(entries, plan_id):
    """Newest controller receipt for this plan as (choice, when, comment id, card id), else None."""
    found = []
    for c in entries:
        if bot(c) and f"<!-- factory-answer:v1:{plan_id}:" in c["body"]:
            match = RECEIPT.fullmatch(c["body"])
            if not match or not immutable(c) or int(match[3]) != plan_id:
                raise ValueError("invalid answer receipt")
            found.append((positive(c.get("id")), match[1], timestamp(match[2]), int(match[4])))
    if not found:
        return None
    comment_id, choice, when, card_id = max(found)
    return choice, when, comment_id, card_id


def vote(reactions, card, plan):
    """Latest owner emoji on the card as (when, choice, reaction id). A tie between answers waits."""
    since, letters = timestamp(card["created_at"]), "ABC"[:len(plan.options)]
    votes = []
    for r in reactions:
        if not owner(r) or r.get("content") not in EMOJI:
            continue
        choice = EMOJI[r["content"]]
        choice = recommendation_letter(plan) if choice == "recommendation" else choice
        when = timestamp(r.get("created_at"))
        if choice and choice in letters and when >= since:
            votes.append((when, choice, positive(r.get("id"))))
    latest = max(votes, default=None)
    if latest is None or len({choice for when, choice, _ in votes if when == latest[0]}) != 1:
        return None
    return latest


def set_labels(repo, number, labels, decided):
    want, drop = ("decision:made", "needs:decision") if decided else ("needs:decision", "decision:made")
    if want not in labels or drop in labels:
        run("issue", "edit", str(number), "--repo", repo, "--add-label", want, "--remove-label", drop)


def reconcile(repo, issue, cards):
    number, labels = issue["number"], {label["name"] for label in issue["labels"]}
    entries = comments(repo, number)
    plan, published = verified_plan(repo, number, entries)
    if not plan.decision_needed:
        return
    plan_id = published["id"]
    found = [c for c in cards if bot(c) and c["body"].endswith(marker(plan_id))]
    if len(found) > 1:
        raise ValueError("ambiguous card")
    card = found[0] if found else None
    if card and (positive(card.get("id")) < plan_id or timestamp(card["created_at"]) < timestamp(published["created_at"])):
        raise ValueError("card predates plan")
    recorded = receipt(entries, plan_id)
    if not recorded:
        if card is None:
            write_json(f"repos/{repo}/issues/{INBOX}/comments", "POST", {"body": card_body(repo, number, plan, plan_id)})
            metric("decision_card", number)
            return set_labels(repo, number, labels, False)
        if not immutable(card):
            raise ValueError("edited card without receipt")
        latest = vote(api(f"repos/{repo}/issues/comments/{card['id']}/reactions?per_page=100", paginate=True), card, plan)
        if not latest:
            return set_labels(repo, number, labels, False)
        when, choice, reaction_id = latest
        stamp = when.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        write_json(f"repos/{repo}/issues/{number}/comments", "POST", {"body": (
            f"Recorded your choice: {choice} ({stamp}).\n\n"
            f"<!-- factory-answer:v1:{plan_id}:{card['id']}:reaction:{reaction_id}:{choice} -->")})
        metric("decision_recorded", number)
        recorded = choice, when, None, card["id"]
    choice, when, _, card_id = recorded
    if card and card["id"] == card_id and card["body"] != collapsed(choice, when, plan_id):
        write_json(f"repos/{repo}/issues/comments/{card_id}", "PATCH", {"body": collapsed(choice, when, plan_id)})
    if "factory:parked" in labels and parking.decision_event(repo, number, entries, plan_id) is not None:
        run("api", "--method", "DELETE", f"repos/{repo}/issues/{number}/labels/factory%3Aparked")
        metric("issue_unparked", number)
    set_labels(repo, number, labels, True)


def main():
    if sys.argv[1:] != ["reconcile"]:
        raise ValueError("invalid operation")
    repo = os.environ["GH_REPO"]
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not allowed or not all(isinstance(item, str) and item for item in allowed):
        raise ValueError("invalid allowlist")
    allowed = {login.casefold() for login in allowed}
    inbox = api(f"repos/{repo}/issues/{INBOX}")
    if not bot(inbox) or inbox["state"] != "open" or "pull_request" in inbox:
        raise ValueError("unverified Decisions issue")
    if any(label["name"] == "factory:halt" for label in inbox["labels"]):
        return
    cards = comments(repo, INBOX)
    skipped = []
    for issue in api(f"repos/{repo}/issues?state=open&per_page=100", paginate=True):
        labels = {label["name"] for label in issue["labels"]}
        if ("pull_request" in issue or issue["user"]["login"].casefold() not in allowed
                or "plan:posted" not in labels or labels & HOLDS
                or not labels & {"needs:decision", "decision:made"}
                or "factory:parked" in labels and "needs:decision" not in labels):
            continue
        try:
            reconcile(repo, issue, cards)
        except (AttributeError, KeyError, OSError, TypeError, ValueError, RuntimeError):
            skipped.append(issue["number"])
    # One bad record must not stall the controller.
    for number in skipped:
        print(f"::warning::Decision skipped for issue #{number}.")


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, RuntimeError, TypeError, ValueError):
        print("Decision processing failed; inspect the run status.", file=sys.stderr)
        sys.exit(1)
