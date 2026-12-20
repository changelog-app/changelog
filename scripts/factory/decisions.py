"""Owner decisions: one card per plan on #79, one receipt on the source issue.

Owner replies on #79 (wakes the controller) or reacts on the card (next wake). The
controller records the latest settled owner choice once, collapses the card and flips labels.
"""

from datetime import datetime, timedelta, timezone
import json
import os
import re
import secrets
import sys

from scripts.factory import parking
from scripts.factory.owner_identity import is_owner, owner_login
from scripts.factory.planner import PLAN_HEADER, admitted_issue, parse_comment, recommendation_letter
from scripts.factory.watchdog import BOT_ID, api, run, write_json


INBOX = 79
EMOJI = {"rocket": "A", "hooray": "B", "heart": "C", "+1": "recommendation"}
HOLDS = {"factory:halt", "factory:rejected"}
# Owner decision 2026-12-14 (Project chat, option C): answer cards by comment; no self-dispatch.
# Anything else the owner writes is a custom answer (#228): plain text, at most CUSTOM_MAX characters.
TARGETED = re.compile(r"#([1-9]\d*)\s+(\S[\s\S]*)")
CUSTOM_MAX = 300
# Replies this much older than the newest collapse were read by an earlier run; only notes use it.
RACE = timedelta(minutes=30)
ANSWER = re.compile(r"(?:#([1-9]\d*)\s+)?([a-e]|ok|yes|no|\?|👍[\U0001F3FB-\U0001F3FF]?|👎[\U0001F3FB-\U0001F3FF]?)", re.I)
RECEIPT = re.compile(r"Recorded your choice: ([ABC]) \((\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)\)\.\n\n"
                     r"<!-- factory-answer:v1:([1-9]\d*):([1-9]\d*):(?:reaction|source|inbox):[1-9]\d*:\1 -->")
# Owner's own words, quoted line by line; assignment tells Copilot to follow them over the plan's options.
CUSTOM = re.compile(r"Recorded your answer \((\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)\):\n\n(?:> [^\n]*\n)+\n"
                    r"<!-- factory-answer:v1:([1-9]\d*):([1-9]\d*):inbox:[1-9]\d*:custom -->")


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
    return f"<!-- factory-decision:v2:{plan_id} -->"


def card_body(repo, number, plan, plan_id):
    letter = recommendation_letter(plan)
    if not plan.decision_needed or not letter:
        raise ValueError("decision recommendation is unclear")
    options = "\n".join(f"{letter_}. " + re.sub(rf"^{letter_}[.:)]\s+", "", text)
                        for letter_, text in zip("ABC", plan.options))
    return (f"@{owner_login()} {plan.question}\n\n{options}\nRecommendation: {letter}\n\n"
            "Reply with the letter or 👍. With several cards open, start each line with the idea number, "
            "e.g. #231 A.\n\n"
            f"Source: https://github.com/{repo}/issues/{number}#issuecomment-{plan_id}\n\n{marker(plan_id)}")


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
    """(source or None, kind): letter, `ok`/`yes`/👍 recommendation, `no`/👎 hold, `?` question, else custom."""
    text = (body or "").strip()
    match = ANSWER.fullmatch(text)
    if not match:
        targeted = TARGETED.fullmatch(text)
        return ((int(targeted[1]), "custom") if targeted else (None, "custom")) if text else None
    word = match[2].lower()
    kind = (word.upper() if len(word) == 1 and "a" <= word <= "e" else "recommendation" if word in ("ok", "yes")
            or word[0] == "👍" else "hold" if word == "no" or word[0] == "👎" else "question")
    return (int(match[1]) if match[1] else None), kind


def per_line(body):
    """`#N …` lines of a multi-line reply with two of them or one letter-style answer, else None.
    Other lines are ignored: #79 "#478 A\\n#483 A\\n\\n(note…)" became one written answer for #478 (#483 got none)."""
    lines = [line.strip() for line in (body or "").strip().splitlines() if line.strip()]
    targeted = [line for line in lines if TARGETED.fullmatch(line)]
    if len(lines) > 1 and (len(targeted) > 1 or any(parse_answer(line)[1] != "custom" for line in targeted)):
        return targeted
    return None


def answer_text(body, number):
    """The owner's own words for one source: its line in a multi-answer reply, else the whole reply."""
    lines = per_line(body)
    line = next((line for line in lines if parse_answer(line)[0] == number), None) if lines else body
    return custom_text(line)


def custom_text(body):
    """Owner's own answer without the `#N` prefix, or None when it can't be recorded safely."""
    text = (body or "").strip()
    text = (targeted[2] if (targeted := TARGETED.fullmatch(text)) else text).strip()
    return text if text and len(text) <= CUSTOM_MAX and "<!--" not in text and "-->" not in text else None


def pending(repo, cards, needed):
    """([(source, created, option letters)] for unanswered (never edited) cards whose source still needs a
    decision, time of the newest collapsed card)."""
    source = re.compile(rf"\nSource: https://github\.com/{re.escape(repo)}/issues/([1-9]\d*)#issuecomment-[1-9]\d*\n\n"
                        r"<!-- factory-decision:v2:[1-9]\d* -->\Z")
    decided = re.compile(r"<!-- factory-decision:v2:[1-9]\d* -->\Z")
    waiting = [(int(m[1]), timestamp(c["created_at"]), set(re.findall(r"(?m)^(?:[^\sA-Z]+ )?([ABC])\. ", c["body"])))
               for c in cards if bot(c) and immutable(c) and (m := source.search(c["body"])) and int(m[1]) in needed]
    since = max((timestamp(c["updated_at"]) for c in cards if bot(c) and not immutable(c) and decided.search(c["body"])),
                default=None)
    return waiting, since


def replies(cards, waiting, since, decided=frozenset()):
    """Owner replies on #79 as ({source: [(when, kind, comment id)]}, [(comment id, note kind, text)]).
    A bare reply needs exactly one card waiting when it was written; otherwise `#<source> <answer>`,
    one per line to answer several at once. Per card: a reply answers any card still waiting that predates it.
    A `#N` reply that answers nothing gets a note unless #N is already decided."""
    answers, notes = {}, []
    # #244: a collapse landed 2 s after a reply its run never read; a global "read up to the newest collapse"
    # cutoff dropped the reply silently. Answers ignore the cutoff; only notes skip old history.
    quiet = since - RACE if since else None
    for c in cards:
        parsed = owner(c) and parse_answer(c.get("body"))
        when = timestamp(c["created_at"])
        if not parsed or any(
                bot(x) and x["body"].endswith(f"<!-- factory-note:v1:{c['id']}:ambiguous -->") for x in cards):
            continue
        target, kind = parsed
        letters = {n: options for n, created, options in waiting if created <= when}
        open_ = sorted(letters)
        old = quiet is not None and when <= quiet
        if not open_:
            if target is not None and target not in decided and not old:
                notes.append((c["id"], "none", f"No decision is waiting for #{target}. Check the number on the card."))
            continue
        if lines := per_line(c.get("body")):
            targets, bad = [parse_answer(line)[0] for line in lines], []
            for line in lines:
                target, kind = parse_answer(line)
                if (target not in letters or targets.count(target) > 1 or kind == "custom" and custom_text(line) is None
                        or len(kind) == 1 and kind not in letters[target]):
                    bad.append(line)
                else:
                    answers.setdefault(target, []).append((when, kind, positive(c.get("id"))))
            if bad and not old:
                notes.append((c["id"], "lines", f"I couldn't use {'this line' if len(bad) == 1 else 'these lines'}: "
                                                f"{', '.join(f'`{line}`' for line in bad)}. Waiting: "
                                                f"{', '.join(f'#{n}' for n in open_)}. Check the number and the letter, "
                                                "then send just those lines again."))
            continue
        if target in open_ or target is None and len(open_) == 1:
            n = target or open_[0]
            if kind == "custom" and custom_text(c.get("body")) is None:
                if not old:
                    notes.append((c["id"], "long", f"Keep a written answer for #{n} under {CUSTOM_MAX} characters of "
                                                   f"plain text. Put details on #{n}, then reply here."))
                continue
            answers.setdefault(n, []).append((when, kind, positive(c.get("id"))))
            if old:
                continue
            if kind == "hold":
                notes.append((c["id"], kind, f"On hold. #{n} stays paused until you reply with a letter."))
            elif kind == "question":
                notes.append((c["id"], kind, f"#{n} stays paused. Ask your question on #{n}, then reply here with a letter."))
        elif target not in decided and not old:
            notes.append((c["id"], "ambiguous", f"More than one decision is waiting ({', '.join(f'#{n}' for n in open_)}). "
                                                f"Start your reply with the issue, like `#{open_[0]} A` or "
                                                f"`#{open_[0]} your answer`."))
    return answers, notes


def note(repo, cards, comment_id, kind, text):
    """One short bot reply per owner comment; Actions-token comments wake nothing."""
    mark = f"<!-- factory-note:v1:{comment_id}:{kind} -->"
    if not any(bot(c) and c["body"].endswith(mark) for c in cards):
        write_json(f"repos/{repo}/issues/{INBOX}/comments", "POST", {"body": f"{text}\n\n{mark}"})


def vote(reactions, card, plan, answers=()):
    """Latest owner answer as (when, choice, kind, id): emoji on the card or reply on #79 after it.
    Hold or question wins time and records nothing. A tie between answers waits."""
    since, letters = timestamp(card["created_at"]), "ABC"[:len(plan.options)]
    votes = []
    for r in reactions:
        if owner(r) and r.get("content") in EMOJI:
            votes.append((timestamp(r.get("created_at")), EMOJI[r["content"]], "reaction", positive(r.get("id"))))
    votes += [(when, kind, "inbox", comment_id) for when, kind, comment_id in answers]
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


def reconcile(repo, issue, cards, answers=()):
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
            return set_labels(repo, number, labels, False)
        if not immutable(card):
            raise ValueError("edited card without receipt")
        letters = "ABC"[:len(plan.options)]
        for _, kind, comment_id in answers:
            if len(kind) == 1 and kind not in letters:
                note(repo, cards, comment_id, "option", f"#{number} only has options {', '.join(letters)}.")
        latest = vote(api(f"repos/{repo}/issues/comments/{card['id']}/reactions?per_page=100", paginate=True),
                      card, plan, answers)
        if not latest:
            return set_labels(repo, number, labels, False)
        when, choice, kind, answer_id = latest
        stamp = when.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        if choice == "custom":
            text = answer_text(next(c["body"] for c in cards if c["id"] == answer_id), number).replace("\r\n", "\n")
            quote = "".join(f"> {line}\n" for line in text.split("\n"))
            receipt_body = (f"Recorded your answer ({stamp}):\n\n{quote}\n"
                            f"<!-- factory-answer:v1:{plan_id}:{card['id']}:inbox:{answer_id}:custom -->")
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
    inbox = api(f"repos/{repo}/issues/{INBOX}")
    if not bot(inbox) or inbox["state"] != "open" or "pull_request" in inbox:
        raise ValueError("unverified Decisions issue")
    if any(label["name"] == "factory:halt" for label in inbox["labels"]):
        return
    cards = comments(repo, INBOX)
    issues = []
    def runs(run_id):
        return api(f"repos/{repo}/actions/runs/{int(run_id)}")

    for issue in api(f"repos/{repo}/issues?state=open&per_page=100", paginate=True):
        labels = {label["name"] for label in issue["labels"]}
        if ("pull_request" in issue or "plan:posted" not in labels or labels & HOLDS
                or not labels & {"needs:decision", "decision:made"}
                or "factory:parked" in labels and "needs:decision" not in labels):
            continue
        # Same admission as assignment: allowlisted authors, verified canary and CodeQL ideas, and Agent QA judge
        # ideas whose runs verify (#303 sat with needs:decision and no card).
        try:
            if admitted_issue(issue["user"]["login"], issue, frozenset(allowed), runs):
                issues.append((issue, labels))
        except (KeyError, OSError, RuntimeError, TypeError, ValueError):
            print(f"::warning::Decision admission check failed for issue #{issue['number']}.")
    waiting, since = pending(repo, cards, {i["number"] for i, labels in issues if "needs:decision" in labels})
    answers, notes = replies(cards, waiting, since, {i["number"] for i, labels in issues if "decision:made" in labels})
    for comment_id, kind, text in notes:
        note(repo, cards, comment_id, kind, text)
    skipped = []
    for issue, _ in issues:
        try:
            reconcile(repo, issue, cards, answers.get(issue["number"], ()))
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
