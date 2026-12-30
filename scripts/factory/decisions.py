"""Owner decisions on the source issue: one card per plan, one receipt beside it.

Owner 2026-12-22 (via coordinator): no Decisions hub; the ask lives on the idea, carries context, and comes only for
owner classes. The owner replies on the idea (wakes the controller) or reacts on the card (next wake). The controller
records the latest settled owner answer once, collapses the card and flips labels.
"""

from datetime import datetime, timedelta, timezone
import json
import os
import re
import secrets
import sys

from scripts.factory import parking
from scripts.factory.owner_identity import answer_text, is_owner, owner_login
from scripts.factory.planner import PLAN_HEADER, admitted_issue, parse_comment, recommendation_letter
from scripts.factory.watchdog import BOT_ID, api, run, write_json


EMOJI = {"rocket": "A", "hooray": "B", "heart": "C", "+1": "recommendation"}
HOLDS = {"factory:halt", "factory:rejected"}
# Any other owner reply on the idea after the card is a written answer (#228): plain text, at most CUSTOM_MAX.
CUSTOM_MAX = 1000
# The factory's own notes for the build, posted with his account (#884): never an answer.
NOTES = ("Decided by factory", "Summary for the build")
# The letter a longer answer starts with: `B. ...`, `**B.** ...`, also after "Owner, 2026-12-29 (from chat):". `A longer ...` is a word.
LED = re.compile(r"(?:Owner, \d{4}-\d\d-\d\d \(from chat\):\s*)?(?:\*\*)?([A-E])(?:(?:[.:)]|[.:)]?\*\*[.:)]?)(?=\s)|\r?\n)")
ANSWER = re.compile(r"([a-e]|ok|yes|no|\?|👍[\U0001F3FB-\U0001F3FF]?|👎[\U0001F3FB-\U0001F3FF]?)[.!]?", re.I)
# `inbox` receipts come from the retired #79 hub, `source` ones from replies on the idea itself.
RECEIPT = re.compile(r"Recorded your choice: ([ABC]) \((\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)\)\.\n\n"
                     r"<!-- factory-answer:v1:([1-9]\d*):([1-9]\d*):(?:reaction|source|inbox):[1-9]\d*:\1 -->")
# Owner's own words, quoted line by line; assignment tells Copilot to follow them over the plan's options.
CUSTOM = re.compile(r"Recorded your answer \((\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)\):\n\n(?:> [^\n]*\n)+\n"
                    r"<!-- factory-answer:v1:([1-9]\d*):([1-9]\d*):(?:inbox|source):[1-9]\d*:custom -->")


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
            or not entry["body"].startswith(PLAN_HEADER)):
        raise ValueError("invalid source plan")
    positive(entry.get("id"))
    return parse_comment(entry["body"]), entry


def marker(plan_id):
    """v3: the card on the idea. v2 cards lived on the retired #79 hub (or, earlier, a command-era source card)."""
    return f"<!-- factory-decision:v3:{plan_id} -->"


def card_body(plan, plan_id):
    letter = recommendation_letter(plan)
    if not plan.decision_needed or not letter:
        raise ValueError("decision is unclear")
    # Plans published before `context` existed point at the plan instead.
    context = plan.context or "What is being built and why: the factory plan above."
    options = "\n".join(f"{letter_}. " + re.sub(rf"^{letter_}[.:)]\s+", "", text)
                        for letter_, text in zip("ABC", plan.options))
    return (f"{plan.question}\n\n{context}\n\n{options}\nRecommendation: {letter}\n\n"
            "Reply here with a letter, `ok` for the recommendation, or your own words.\n\n"
            f"{marker(plan_id)}")


def collapsed(choice, when, plan_id):
    decided = "your own answer" if choice == "custom" else choice
    return f"✅ Decided: {decided} ({when.astimezone(timezone.utc).date()})\n\n{marker(plan_id)}"


def receipt(entries, plan_id):
    """Newest controller receipt for this plan as (choice, when, comment id, card id), else None."""
    found = []
    for c in entries:
        if bot(c) and f"<!-- factory-answer:v1:{plan_id}:" in c["body"]:
            if match := RECEIPT.fullmatch(c["body"]):
                choice, when, plan, card = match[1], match[2], match[3], match[4]
            elif match := CUSTOM.fullmatch(c["body"]):
                choice, when, plan, card = "custom", match[1], match[2], match[3]
            if not match or not immutable(c) or int(plan) != plan_id:
                raise ValueError("invalid answer receipt")
            found.append((positive(c.get("id")), choice, timestamp(when), int(card)))
    if not found:
        return None
    comment_id, choice, when, card_id = max(found)
    return choice, when, comment_id, card_id


def parse_answer(body):
    """Kind of an owner reply: letter, `ok`/`yes`/👍 recommendation, `no`/👎 hold, `?` question, else custom.
    None: empty, or one of the factory's NOTES."""
    text = answer_text(body)
    if text.startswith(NOTES):
        return None
    match = ANSWER.fullmatch(text)
    if not match:
        return "custom" if text else None
    word = match[1].lower()
    return (word.upper() if len(word) == 1 and "a" <= word <= "e" else "recommendation" if word in ("ok", "yes")
            or word[0] == "👍" else "hold" if word == "no" or word[0] == "👎" else "question")


def custom_text(body):
    """Owner's own answer, or None when it can't be recorded safely."""
    text = (body or "").strip()
    return text if text and len(text) <= CUSTOM_MAX and "<!--" not in text and "-->" not in text else None


def led(body):
    """The letter an answer too long to record starts with. Another capital letter on its own, also the "A" of "A test", may be another
    option: then he is asked again. His comment stays, and the builder reads it."""
    text = (body or "").strip()
    match = LED.match(text)
    return match[1] if match and set(re.findall(r"\b[A-E]\b", text)) == {match[1]} else None


def note_mark(comment_id, kind):
    return f"<!-- factory-note:v1:{comment_id}:{kind} -->"


def replies(entries, card):
    """Owner replies on the idea after the card as ([(when, kind, comment id)], [(comment id, note kind, text)])."""
    since, answers, notes, untold = timestamp(card["created_at"]), [], [], None
    for c in entries:
        if bot(c) and c["body"].endswith(note_mark(untold, "long")):
            untold = None
        kind = owner(c) and timestamp(c["created_at"]) >= since and parse_answer(c.get("body"))
        if not kind:
            continue
        if kind == "custom" and custom_text(c.get("body")) is None and not (kind := led(c.get("body"))):
            untold = c["id"]
            notes.append((c["id"], "long", f"I couldn't record that as your answer: keep it under {CUSTOM_MAX} "
                                           "characters of plain text, or reply with a letter."))
            continue
        if kind == "custom" and untold:
            continue  # He goes on writing and doesn't know yet that the answer before it wasn't recorded.
        answers.append((timestamp(c["created_at"]), kind, positive(c.get("id"))))
        if kind == "hold":
            notes.append((c["id"], kind, "On hold. This stays paused until you reply with a letter."))
        elif kind == "question":
            notes.append((c["id"], kind, "Paused. Ask your question here, then reply with a letter."))
    return answers, notes


def note(repo, number, entries, comment_id, kind, text):
    """One short bot reply per owner comment; Actions-token comments wake nothing."""
    mark = note_mark(comment_id, kind)
    if not any(bot(c) and c["body"].endswith(mark) for c in entries):
        write_json(f"repos/{repo}/issues/{number}/comments", "POST", {"body": f"{text}\n\n{mark}"})


def vote(reactions, card, plan, answers=()):
    """Latest owner answer as (when, choice, kind, id): emoji on the card or a reply on the idea after it.
    Hold or question wins time and records nothing. A tie between answers waits."""
    since, letters = timestamp(card["created_at"]), "ABC"[:len(plan.options)]
    votes = []
    for r in reactions:
        if owner(r) and r.get("content") in EMOJI:
            votes.append((timestamp(r.get("created_at")), EMOJI[r["content"]], "reaction", positive(r.get("id"))))
    votes += [(when, kind, "source", comment_id) for when, kind, comment_id in answers]
    votes = [(when, recommendation_letter(plan) if choice == "recommendation" else choice, kind, n)
             for when, choice, kind, n in votes if when >= since]
    votes = [v for v in votes if v[1] in ("hold", "question", "custom") or v[1] and v[1] in letters]
    latest = max(votes, default=None)
    if latest is None or len({choice for when, choice, *_ in votes if when == latest[0]}) != 1:
        return None
    return None if latest[1] in ("hold", "question") else latest


def set_labels(repo, number, labels, decided):
    want, drop = ("decision:made", "needs:decision") if decided else ("needs:decision", "decision:made")
    if want not in labels or drop in labels:
        run("issue", "edit", str(number), "--repo", repo, "--add-label", want, "--remove-label", drop)


def reconcile(repo, issue):
    number, labels = issue["number"], {label["name"] for label in issue["labels"]}
    entries = comments(repo, number)
    plan, published = verified_plan(repo, number, entries)
    if not plan.decision_needed:
        return
    plan_id = published["id"]
    found = [c for c in entries if bot(c) and c["body"].endswith(marker(plan_id))]
    if len(found) > 1:
        raise ValueError("ambiguous card")
    card = found[0] if found else None
    if card and (positive(card.get("id")) < plan_id or timestamp(card["created_at"]) < timestamp(published["created_at"])):
        raise ValueError("card predates plan")
    recorded = receipt(entries, plan_id)
    if not recorded:
        if card is None:
            write_json(f"repos/{repo}/issues/{number}/comments", "POST", {"body": card_body(plan, plan_id)})
            return set_labels(repo, number, labels, False)
        if not immutable(card):
            raise ValueError("edited card without receipt")
        answers, notes = replies(entries, card)
        letters = "ABC"[:len(plan.options)]
        notes += [(comment_id, "option", f"This decision only has options {', '.join(letters)}.")
                  for _, kind, comment_id in answers if len(kind) == 1 and kind not in letters]
        for comment_id, kind, text in notes:
            note(repo, number, entries, comment_id, kind, text)
        latest = vote(api(f"repos/{repo}/issues/comments/{card['id']}/reactions?per_page=100", paginate=True),
                      card, plan, answers)
        if not latest:
            return set_labels(repo, number, labels, False)
        when, choice, kind, answer_id = latest
        stamp = when.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        if choice == "custom":
            text = custom_text(next(c["body"] for c in entries if c["id"] == answer_id)).replace("\r\n", "\n")
            quote = "".join(f"> {line}\n" for line in text.split("\n"))
            receipt_body = (f"Recorded your answer ({stamp}):\n\n{quote}\n"
                            f"<!-- factory-answer:v1:{plan_id}:{card['id']}:source:{answer_id}:custom -->")
        else:
            receipt_body = (f"Recorded your choice: {choice} ({stamp}).\n\n"
                            f"<!-- factory-answer:v1:{plan_id}:{card['id']}:{kind}:{answer_id}:{choice} -->")
        write_json(f"repos/{repo}/issues/{number}/comments", "POST", {"body": receipt_body})
        recorded = choice, when, None, card["id"]
    choice, when, _, card_id = recorded
    if card and card["id"] == card_id and card["body"] != collapsed(choice, when, plan_id):
        write_json(f"repos/{repo}/issues/comments/{card_id}", "PATCH", {"body": collapsed(choice, when, plan_id)})
    if "factory:parked" in labels and parking.decision_event(repo, number, entries, plan_id) is not None:
        run("api", "--method", "DELETE", f"repos/{repo}/issues/{number}/labels/factory%3Aparked")
    set_labels(repo, number, labels, True)


def prior_answers(repo, limit=30):
    """Recorded owner answers, newest first, one line each: what the planner must stay consistent with."""
    lines = []
    rows = api(f"repos/{repo}/issues?state=all&labels=decision%3Amade&sort=updated&direction=desc&per_page=100")
    for issue in rows[:limit]:
        if "pull_request" in issue:
            continue
        try:
            entries = comments(repo, issue["number"])
            plan, published = verified_plan(repo, issue["number"], entries)
            found = receipt(entries, published["id"])
        except (KeyError, TypeError, ValueError):
            continue
        if not found or not plan.decision_needed:
            continue
        choice, _, receipt_id, _ = found
        if choice == "custom":
            body = next(c["body"] for c in entries if c["id"] == receipt_id)
            answer = "own words: " + " ".join(line[2:] for line in body.splitlines() if line.startswith("> "))
        else:
            index = "ABC".index(choice)
            answer = f"{choice}. {plan.options[index]}" if index < len(plan.options) else choice
        lines.append(f"- #{issue['number']}: {plan.question} → {answer}"[:400])
    return "\n".join(lines) or "None recorded yet."


# Owner 2026-12-23 02:35Z: asks post without a mention (card + `needs:decision`; he checks that view). One still open
# and unanswered after REMIND gets one ping on its item; the marker names the label event, so it never repeats.
REMIND = timedelta(hours=24)
REMINDER = "<!-- factory-ask-reminder:v1:{} -->"


def remind(repo, now):
    """Ping the owner once per `needs:decision` label event older than REMIND with no owner comment since."""
    pinged = []
    for item in api(f"repos/{repo}/issues?state=open&labels=needs%3Adecision&per_page=100", paginate=True):
        n = item["number"]
        events = [e for e in api(f"repos/{repo}/issues/{n}/timeline?per_page=100", paginate=True)
                  if e.get("event") == "labeled" and (e.get("label") or {}).get("name") == "needs:decision"]
        if not events:
            continue
        asked = max(events, key=lambda e: (e["created_at"], e["id"]))
        since = datetime.fromisoformat(asked["created_at"].replace("Z", "+00:00"))
        if now - since < REMIND:
            continue
        mark = REMINDER.format(int(asked["id"]))
        rows = api(f"repos/{repo}/issues/{n}/comments?per_page=100", paginate=True)
        if any(bot(c) and mark in c["body"] for c in rows) or any(
                is_owner(c.get("user") or {}) and c["created_at"] > asked["created_at"] and parse_answer(c["body"]) for c in rows):
            continue
        write_json(f"repos/{repo}/issues/{n}/comments", "POST", {"body": (
            f"@{owner_login()} This has waited a day for your decision. The question and options are above; "
            f"reply here.\n\n{mark}")})
        pinged.append(n)
    return pinged


def main():
    if sys.argv[1:] == ["answers"]:
        # Planner input only; never block planning on it.
        try:
            text = prior_answers(os.environ["GH_REPO"])
        except (KeyError, OSError, RuntimeError, TypeError, ValueError):
            print("::warning::Prior owner answers unavailable.")
            text = "Unavailable this run."
        fence = "EOF_" + secrets.token_hex(16)
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
            out.write(f"text<<{fence}\n{text}\n{fence}\n")
        return
    if sys.argv[1:] != ["reconcile"]:
        raise ValueError("invalid operation")
    repo = os.environ["GH_REPO"]
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not allowed or not all(isinstance(item, str) and item for item in allowed):
        raise ValueError("invalid allowlist")
    allowed = {login.casefold() for login in allowed}
    try:
        if pinged := remind(repo, datetime.now(timezone.utc)):
            print(f"Decision reminders: {pinged}")
    except (KeyError, OSError, RuntimeError, TypeError, ValueError):
        print("::warning::Decision reminders skipped.")
    skipped = []
    for issue in api(f"repos/{repo}/issues?state=open&per_page=100", paginate=True):
        labels = {label["name"] for label in issue["labels"]}
        if ("pull_request" in issue or "plan:posted" not in labels or labels & HOLDS
                or not labels & {"needs:decision", "decision:made"}
                or "factory:parked" in labels and "needs:decision" not in labels):
            continue
        # Same admission as assignment: allowlisted authors and verified factory ideas (#303 sat with needs:decision
        # and no card).
        try:
            if admitted_issue(issue["user"]["login"], issue, frozenset(allowed)):
                reconcile(repo, issue)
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
