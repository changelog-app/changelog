"""Handle synthetic-data-only decision reminders and owner replies."""

from datetime import datetime, timedelta, timezone
from dataclasses import dataclass
import json
import os
import re
import subprocess
import sys
from urllib.parse import quote

from scripts.factory.planner import parse_comment
from scripts.factory import decision_inbox, parking
from scripts.factory.planner_followup import decision_brief
from scripts.factory.watchdog import api as sweep_api, metric, run
from scripts.factory.sweep_transport import transport
from scripts.factory.decision_reactions import candidates
from scripts.factory.owner_identity import is_owner, legacy_owner_logins, owner_login


_BOT = 41898282


class InvalidDecision(ValueError):
    pass


def timestamp(value):
    if not isinstance(value, str):
        raise ValueError("invalid timestamp")
    when = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if when.tzinfo is None:
        raise ValueError("missing timezone")
    return when


def valid_reply(comment, brief_time, option_count, *, include_reject=False):
    if not isinstance(comment, dict) or not isinstance(comment.get("user"), dict):
        return False
    if not is_owner(comment["user"]):
        return False
    if comment.get("updated_at") != comment.get("created_at") or timestamp(comment["created_at"]) <= brief_time:
        return False
    body = comment.get("body", "").strip()
    if body == "/approve" or (include_reject and body == "/reject"):
        return True
    match = re.fullmatch(r"/decide ([ABC])", body)
    return bool(match and "ABC".index(match.group(1)) < option_count)


def state(comments):
    bot_comments = [
        comment for comment in comments
        if isinstance(comment, dict) and isinstance(comment.get("user"), dict)
        and comment["user"].get("id") == _BOT
    ]
    plans = [comment for comment in bot_comments if "Factory plan (v1)" in comment.get("body", "")]
    if len(plans) != 1 or not isinstance(plans[0].get("id"), int) or plans[0]["id"] <= 0:
        raise InvalidDecision("ambiguous decision")
    marker = f'<!-- factory-decision:v2:{plans[0]["id"]} -->'
    reminder = f'<!-- factory-decision-reminder:v2:{plans[0]["id"]} -->'
    briefs = [comment for comment in bot_comments if marker in comment.get("body", "")]
    if len(briefs) != 1:
        raise InvalidDecision("ambiguous decision")
    brief = briefs[0]
    if any(item.get("created_at") != item.get("updated_at") for item in (brief, plans[0])):
        raise InvalidDecision("edited decision")
    plan = parse_comment(plans[0]["body"])
    if not plan.decision_needed:
        raise InvalidDecision("not a decision")
    brief_time = timestamp(brief["created_at"])
    replies = {
        comment["body"].strip() for comment in comments
        if valid_reply(comment, brief_time, len(plan.options), include_reject=True)
    }
    reminded = any(reminder in comment.get("body", "") for comment in bot_comments)
    return plan, brief_time, len(replies) == 1, reminded, len(replies) > 1, plans[0]["id"]


def api(path, paginate=False):
    try:
        return sweep_api(path, paginate=paginate)
    except ValueError:
        # A bad transport response is not evidence to reopen a decision.
        raise RuntimeError("invalid API response") from None


def comments(repo, issue):
    entries = api(f"repos/{repo}/issues/{issue}/comments?per_page=100", paginate=True)
    if any(e.get("issue_url") != f"https://api.github.com/repos/{repo}/issues/{issue}" for e in entries):
        raise ValueError("misbound issue comment")
    return entries


def immutable(comment):
    return isinstance(comment.get("created_at"), str) and comment["created_at"] == comment.get("updated_at")


def bot(comment):
    return comment.get("user", {}).get("id") == _BOT


def owner(comment):
    return is_owner(comment.get("user", {}))


def reaction_brief_matches(body, plan, plan_id):
    return any(body.rstrip("\n") == decision_brief(plan, plan_id, mention=login).rstrip("\n")
               for login in legacy_owner_logins())


def identifier(comment):
    value = comment.get("id")
    if type(value) != int or value <= 0:
        raise ValueError("invalid GitHub id")
    return value


def verified_plan(repo, number, entries):
    plans = [entry for entry in entries if bot(entry) and "Factory plan (v1)" in entry["body"]]
    if len(plans) != 1:
        raise ValueError("ambiguous plan")
    entry = plans[0]
    if (not immutable(entry) or entry["issue_url"] != f"https://api.github.com/repos/{repo}/issues/{number}"
            or entry["body"].splitlines()[0] != "Factory plan (v1)"):
        raise ValueError("invalid source plan")
    identifier(entry)
    return parse_comment(entry["body"]), entry


def legacy_brief(entries, plan, published):
    plan_id = identifier(published)
    marker = f"<!-- factory-decision:v2:{plan_id} -->"
    briefs = [e for e in entries if bot(e) and marker in e["body"]]
    if not briefs:
        return None
    brief = briefs[0]
    if (len(briefs) != 1 or not immutable(brief) or identifier(brief) <= plan_id
            or brief["issue_url"] != published["issue_url"] or timestamp(brief["created_at"]) < timestamp(published["created_at"])
            or not (reaction_brief_matches(brief["body"], plan, plan_id)
                    or decision_inbox.legacy_command_matches(brief["body"], plan, plan_id))):
        raise ValueError("invalid legacy brief")
    return brief


@dataclass(frozen=True)
class Answer:
    when: datetime
    kind: str
    event_id: int
    choice: str
    content: str

    @property
    def day(self):
        return self.when.astimezone(timezone.utc).date()

    def receipt(self, plan_id, card_id):
        event_time = self.when.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")
        return (f"Recorded your choice: {self.choice} ({event_time}).\n\n"
                f"<!-- factory-answer:v1:{plan_id}:{card_id}:{self.kind}:{self.event_id}:{self.choice} -->")

    def collapsed(self, plan_id):
        return (f"✅ Decided: {self.choice} ({self.day})\n\n"
                f"<!-- factory-decision:v2:{plan_id} -->")


def latest_answer(repo, number, entries, inbox_entries, reactions, plan, published, card, *, legacy=False):
    when = timestamp(card["created_at"])
    events = []
    for kind, stream in (("source", entries), ("inbox", inbox_entries)):
        for item in stream:
            if not owner(item) or not immutable(item):
                continue
            body = item["body"].strip()
            if kind == "inbox":
                target = rf"(?:{re.escape(repo)})?#{number}"
                scoped = re.fullmatch(rf"(/decide|/approve|/reject|/hold|/question) {target}(\s[\s\S]*)?", body)
                if not scoped:
                    continue
                body = scoped[1] + (scoped[2] or "")
            if body == "/reject" and timestamp(item["created_at"]) > (
                timestamp(published["created_at"]) if kind == "source" else when
            ):
                events.append(Answer(timestamp(item["created_at"]), kind, identifier(item), "reject", body))
                continue
            if not re.match(r"^/(?:decide|approve|reject|hold|question)(?:\s|$)", body) or timestamp(item["created_at"]) <= when:
                continue
            match = re.fullmatch(r"/decide ([ABC])", body)
            choice = match[1] if match else "invalid"
            if body == "/approve":
                choice = decision_inbox.recommendation_letter(plan) or ("recommendation" if legacy else "invalid")
            elif body in ("/hold", "/question"):
                choice = body[1:]
            events.append(Answer(timestamp(item["created_at"]), kind, identifier(item), choice, body))
    for created_at, reaction_id, choice, content in candidates(reactions, when, len(plan.options)):
        if choice == "recommendation":
            choice = decision_inbox.recommendation_letter(plan) or "invalid"
        events.append(Answer(created_at, "reaction", reaction_id, choice, content))
    if not events:
        return None
    if any(e.choice == "reject" for e in events):
        if all(e.choice == "reject" for e in events):
            return max(events, key=lambda e: e.when)
        return Answer(max(e.when for e in events), "source" if legacy else "ambiguous", 0, "ambiguous", "")
    latest = max(e.when for e in events)
    winners = [e for e in events if e.when == latest]
    if (len(winners) != 1 or (legacy and winners[0].kind == "source" and
            len({e.content for e in events if e.kind == "source" and
                 (e.choice == "recommendation" or e.choice in tuple("ABC"[:len(plan.options)]))}) > 1)):
        kind = "source" if legacy and all(e.kind == "source" for e in winners) else "ambiguous"
        return Answer(latest, kind, 0, "ambiguous", "")
    winner = winners[0]
    if winner.choice in ("A", "B", "C") and "ABC".index(winner.choice) >= len(plan.options):
        return Answer(winner.when, winner.kind, winner.event_id, "invalid", winner.content)
    return winner


def acknowledge_reaction(number, entries, plan_id, choice, assign_enabled, assigned=False):
    if not choice:
        return
    result, reaction_id, content = choice
    marker_id = "ambiguous" if result == "ambiguous" else str(reaction_id)
    marker = f"<!-- factory-reaction-ack:v1:{plan_id}:{marker_id} -->"
    if any(item.get("user", {}).get("id") == _BOT and marker in item.get("body", "") for item in entries):
        return
    if result == "ambiguous":
        message = f"@{owner_login()} Two answers have the same timestamp. Please remove all but your choice."
    elif result == "invalid":
        message = f"@{owner_login()} That reaction has no matching option. Please choose an option shown above."
    elif result == "hold":
        message = ("Got it: hold (👎). Copilot is already assigned; please comment with changes."
                   if assigned else "Got it: hold (👎). Assignment is paused.")
    elif result == "question":
        message = ("Got it: question (😕). Copilot is already assigned; please comment with your question."
                   if assigned else "Got it: question (😕). I'll wait for your comment.")
    else:
        emoji = {"+1": "👍", "rocket": "🚀", "hooray": "🎉", "heart": "❤️"}[content]
        selection = "recommendation" if result == "recommendation" else result
        if assigned:
            status = "Copilot is already assigned; please comment with changes."
        elif assign_enabled:
            status = "Assignment will check your answer."
        else:
            status = "Waiting for the assignment switch; it starts automatically."
        message = f"Got it: {selection} ({emoji}). {status}"
    transport.command(
        ["gh", "issue", "comment", str(number), "--body", f"{message}\n\n{marker}"],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    )


def remind(number, entries, plan_id, brief, answer):
    reminder = f"<!-- factory-decision-reminder:v2:{plan_id} -->"
    reminded = any(bot(e) and reminder in e["body"] for e in entries)
    conflicted = answer and answer.choice == "ambiguous"
    if ((not answer or answer.choice in {"ambiguous", "invalid"}) and not reminded
            and datetime.now(timezone.utc) >= timestamp(brief["created_at"]) + timedelta(hours=48)):
        message = ("Conflicting replies need resolving; remove superseded replies." if conflicted else
                   "A decision is waiting. If replies conflict, remove superseded replies.")
        transport.command(["gh", "issue", "comment", str(number), "--body",
                        f"@{owner_login()} {message}\n\n{reminder}"],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        metric("decision_reminded", number)


@dataclass(frozen=True)
class Receipt:
    event_time: datetime
    written: datetime
    comment_id: int
    body: str
    collapsed: str


def receipt_history(entries, plan_id, card_id):
    prefix = f"<!-- factory-answer:v1:{plan_id}:{card_id}:"
    pattern = (r"Recorded your choice: ([ABC]) \((\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)\)\.\n\n" + re.escape(prefix)
               + r"(reaction|source|inbox):([1-9]\d*):\1 -->")
    history = []
    for entry in entries:
        if bot(entry) and prefix in entry["body"]:
            match = re.fullmatch(pattern, entry["body"])
            if not match or not immutable(entry):
                raise ValueError("invalid answer receipt")
            event_time, written = timestamp(match[2]), timestamp(entry["created_at"])
            if event_time > written:
                raise ValueError("answer receipt predates event")
            history.append(Receipt(event_time, written, identifier(entry), entry["body"],
                                   f"✅ Decided: {match[1]} ({event_time.date()})\n\n<!-- factory-decision:v2:{plan_id} -->"))
    history.sort(key=lambda r: (r.written, r.comment_id))
    if any(a.event_time >= b.event_time for a, b in zip(history, history[1:])):
        raise ValueError("out-of-order answer receipts")
    return history


def update_card(repo, card, body):
    run("api", "--method", "PATCH", f"repos/{repo}/issues/comments/{identifier(card)}", "-f", f"body={body}")


_STATUS = {"hold": "You put this decision on hold.", "question": "What would you like to know?",
           "invalid": "That choice isn't one of the options.",
           "reject": "You rejected this plan. No assignment will start from this decision.",
           "ambiguous": "Conflicting answers. Leave only your choice. If the card reopened, send it again."}


def status_body(number, plan_id, card_id, choice, when):
    marker = f"<!-- factory-inbox-status:v1:{plan_id}:{card_id}:{choice}:{when.isoformat()} -->"
    return f"#{number}: {_STATUS[choice]}\n\n{marker}"


def last_pause(number, plan_id, card_id, entries):
    pattern = rf"\n\n<!-- factory-inbox-status:v1:{plan_id}:{card_id}:(\w+):([^ ]+) -->\Z"
    pauses = []
    for entry in entries:
        if not bot(entry) or not immutable(entry):
            continue
        match = re.search(pattern, entry["body"])
        if match and match[1] in _STATUS:
            when = timestamp(match[2])
            if entry["body"] == status_body(number, plan_id, card_id, match[1], when):
                pauses.append((when, match[1] != "ambiguous"))
    return max(pauses, default=None)


def reconcile_card(repo, number, plan, published, entries, inbox_entries, card, inbox_number, *, verify_only=False):
    plan_id, card_id = identifier(published), identifier(card)
    canonical = decision_inbox.card_body(repo, number, plan, plan_id)
    history = receipt_history(entries, plan_id, card_id)
    folded = card["body"] != canonical
    if folded and not any(record.collapsed == card["body"] for record in history):
        raise ValueError("collapsed card has no trusted receipt")
    reactions = api(f"repos/{repo}/issues/comments/{card_id}/reactions?per_page=100", paginate=True)
    # Never certify reactions fetched across a card edit or a move to another issue.
    live = api(f"repos/{repo}/issues/comments/{card_id}")
    if any(live[key] != card[key] for key in ("id", "issue_url", "body", "created_at", "updated_at")) or not bot(live):
        raise ValueError("card changed during reconciliation")
    answer = latest_answer(repo, number, entries, inbox_entries, reactions, plan, published, card)
    if answer and answer.choice in ("A", "B", "C"):
        receipt = answer.receipt(plan_id, card_id)
        last = history[-1] if history else None
        recorded = last and receipt == last.body
        stale = last and not recorded and answer.when <= last.event_time
        paused = last_pause(number, plan_id, card_id, inbox_entries)
        stale = stale or (paused and (answer.when < paused[0] or answer.when == paused[0] and paused[1]))
        if (answer.kind == "reaction" and not immutable(card)
                and not (folded and recorded and card["body"] == answer.collapsed(plan_id))):
            stale = stale or answer.when <= timestamp(card["updated_at"])
        if not stale:
            if verify_only:
                return bool(recorded and card["body"] == answer.collapsed(plan_id))
            if not recorded:
                run("issue", "comment", str(number), "--repo", repo, "--body", receipt)
            if card["body"] != answer.collapsed(plan_id):
                update_card(repo, card, answer.collapsed(plan_id))
            return True
    if verify_only:
        return None if answer and answer.choice == "reject" else False
    if answer and answer.choice in _STATUS:
        message = status_body(number, plan_id, card_id, answer.choice, answer.when)
        if not any(bot(item) and immutable(item) and item["body"] == message for item in inbox_entries):
            run("issue", "comment", str(inbox_number), "--repo", repo, "--body", message)
    if folded:
        update_card(repo, card, canonical)
    return None if answer and answer.choice == "reject" else False


def live_labels(repo, number):
    issue = api(f"repos/{repo}/issues/{number}")
    labels = {label["name"] for label in issue["labels"]}
    if (issue["state"] != "open" or "pull_request" in issue or labels & {"factory:halt", "factory:rejected"}
            or not labels.intersection({"needs:decision", "decision:made", "plan:posted", "factory:parked"})):
        return set()
    return labels


def update_labels(repo, number, labels, answered):
    path = f"repos/{repo}/issues/{number}/labels"
    wanted, unwanted = ("decision:made", "needs:decision") if answered else ("needs:decision", "decision:made")
    if wanted not in labels:
        repo_labels = api(f"repos/{repo}/labels?per_page=100", paginate=True)
        if not any(label["name"] == wanted for label in repo_labels):
            color = "146b3a" if answered else "c26b00"
            transport.command(["gh", "label", "create", wanted, "--repo", repo, "--color", color],
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        transport.command(["gh", "api", "--method", "POST", path, "-f", f"labels[]={wanted}"],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    if unwanted in labels:
        transport.command(["gh", "api", "--method", "DELETE", f"{path}/{quote(unwanted, safe='')}"],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def restore_waiting(repo, number):
    labels = live_labels(repo, number)
    if "decision:made" in labels:
        update_labels(repo, number, labels, False)


def legacy_answer(repo, number, entries, plan, published, brief):
    reactable = reaction_brief_matches(brief["body"], plan, identifier(published))
    reactions = api(f"repos/{repo}/issues/comments/{identifier(brief)}/reactions?per_page=100",
                    paginate=True) if reactable else []
    return latest_answer(repo, number, entries, [], reactions, plan, published, brief, legacy=True)


def unpark_answered(repo, number, plan_id, brief_id, initial_entries, *, inbox_number=None):
    required = {"factory:parked", "decision:made"}
    if not required <= live_labels(repo, number):
        return False
    event_id = parking.decision_event(repo, number, initial_entries, plan_id)
    if event_id is None:
        return False
    inbox = decision_inbox.find_inbox(repo)
    inbox_entries = comments(repo, inbox["number"]) if inbox else []
    card = decision_inbox.find_card(repo, number, plan_id, inbox_entries)
    entries = comments(repo, number)
    plan, published = verified_plan(repo, number, entries)
    if identifier(published) != plan_id or not plan.decision_needed:
        raise InvalidDecision("decision plan changed")
    brief = legacy_brief(entries, plan, published)
    bound = any(bot(e) and "<!-- factory-inbox:v1:" in e["body"] for e in entries)
    if inbox_number is None:
        if bound or card or not brief or identifier(brief) != brief_id:
            raise InvalidDecision("legacy decision target changed")
        answer = legacy_answer(repo, number, entries, plan, published, brief)
        answered = answer and answer.choice in ("A", "B", "C", "recommendation", "reject")
        assignable = answered and answer.choice != "reject"
    else:
        if not (bound and inbox and inbox["number"] == inbox_number and card and identifier(card) == brief_id):
            raise InvalidDecision("inbox decision target changed")
        # With both records present, ensure_card only validates; it cannot publish.
        decision_inbox.ensure_card(repo, inbox, {"number": number}, plan, plan_id, entries, inbox_entries)
        result = reconcile_card(repo, number, plan, published, entries, inbox_entries, card, inbox_number,
                                verify_only=True)
        assignable, answered = result is True, result is not False
    if not answered:
        restore_waiting(repo, number)
        return False
    if (not parking.decision_matches(repo, number, entries, plan_id, event_id=event_id)
            or not required <= live_labels(repo, number)):
        return False
    path = f"repos/{repo}/issues/{number}/labels/factory%3Aparked"
    transport.command(["gh", "api", "--method", "DELETE", path],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    return assignable


def main():
    skipped = set()
    reasons = set()

    def skip(number, code="decision_error"):
        skipped.add(number)
        reasons.add(f"{number}:{code}")

    try:
        sweep(skip, skipped)
    finally:
        if reasons and (output := os.environ.get("GITHUB_OUTPUT")):
            with open(output, "a", encoding="utf-8") as file:
                print("skipped=" + " ".join(map(str, sorted(skipped)[:100])), file=file)
                print("reasons=" + " ".join(sorted(reasons)), file=file)


def sweep(skip, skipped):
    repo = os.environ["GH_REPO"]
    if sys.argv[1:] not in (["remind"], ["reconcile"], ["probe"]):
        raise ValueError("invalid operation")
    reconcile = sys.argv[1] == "reconcile"
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not allowed or not all(isinstance(item, str) and item for item in allowed):
        raise ValueError("invalid allowlist")
    allowed = {login.casefold() for login in allowed}
    issues = api(f"repos/{repo}/issues?state=open&per_page=100", paginate=True)
    if sys.argv[1] == "probe":
        inbox = decision_inbox.find_inbox(repo)
        inbox_entries = comments(repo, inbox["number"]) if inbox else []
        for issue in issues:
            labels = {item["name"] for item in issue["labels"]}
            if ("pull_request" in issue or issue["user"]["login"].casefold() not in allowed
                    or not {"plan:posted", "needs:decision"} <= labels or "factory:halt" in labels):
                continue
            number = issue["number"]
            entries = comments(repo, number)
            plan, published = verified_plan(repo, number, entries)
            if plan.decision_needed:
                card = decision_inbox.find_card(repo, number, identifier(published), inbox_entries)
                if card:
                    reconcile_card(repo, number, plan, published, entries, inbox_entries, card,
                                   inbox["number"], verify_only=True)
        return
    inbox, inbox_entries, waiting = None, [], []
    looked_up_inbox = False
    existing, existing_entries = None, []
    tick = os.environ.get("FACTORY_TICK") == "true"

    dispatch_candidates = []
    for issue in issues:
        number = issue["number"]
        if type(number) != int or number <= 0:
            raise ValueError("invalid inventory number")
        try:
            labels = {item["name"] for item in issue["labels"]}
            if ("pull_request" in issue or issue["user"]["login"].casefold() not in allowed
                    or labels & {"factory:halt", "factory:rejected"}
                    or not labels.intersection({"needs:decision", "decision:made", "plan:posted", "factory:parked"})):
                continue
            labels = live_labels(repo, number)
            if not labels:
                continue
            entries = comments(repo, number)
            parked_target = None
            if not labels.intersection({"needs:decision", "decision:made", "plan:posted"}):
                condition = parking.condition(repo, number, entries)
                if not condition or condition[0] != "decision":
                    continue
                parked_target = condition[1]
            plan, published = verified_plan(repo, number, entries)
            if not plan.decision_needed:
                if "decision:made" in labels:
                    restore_waiting(repo, number)
                continue
            plan_id = identifier(published)
            if parked_target is not None and parked_target != plan_id:
                continue
            legacy = legacy_brief(entries, plan, published)
            assigned = any(a.get("id") == 198982749 or a.get("login") == "copilot-swe-agent[bot]"
                           for a in issue.get("assignees", []))
            enabled = os.environ.get("FACTORY_ASSIGN_ENABLED") == "true"
            orphan = None
            bound = any(bot(e) and "<!-- factory-inbox:v1:" in e["body"] for e in entries)
            if legacy:
                reactable = reaction_brief_matches(legacy["body"], plan, plan_id)
                if bound and reactable:
                    raise ValueError("ambiguous reaction target")
                prior_reply = any(owner(e) and (timestamp(e["created_at"]) >= timestamp(legacy["created_at"])
                                                 or (e["body"].strip() == "/reject" and
                                                     timestamp(e["created_at"]) > timestamp(published["created_at"])))
                                  or bot(e) and "<!-- factory-command-ack:" in e["body"] for e in entries)
                migrate = (reconcile and not reactable and not prior_reply and
                           decision_inbox.recommendation_letter(plan) and "decision:made" not in labels
                           and not assigned and "factory:parked" not in labels)
                if not (bound or migrate):
                    if not looked_up_inbox and not inbox:
                        existing = decision_inbox.find_inbox(repo)
                        existing_entries = comments(repo, existing["number"]) if existing else []
                        looked_up_inbox = True
                    if inbox or existing:
                        orphan = decision_inbox.find_card(repo, number, plan_id, inbox_entries if inbox else existing_entries)
                        if orphan and reactable:
                            raise ValueError("ambiguous reaction target")
                if bound or migrate or orphan:
                    legacy = None
            if not legacy:
                if not bound and not orphan and "decision:made" in labels:
                    raise InvalidDecision("missing decision brief")
                if not reconcile and not (bound or orphan):
                    continue
                if inbox is None:
                    candidate = decision_inbox.ensure_inbox(repo)
                    inbox_entries = comments(repo, candidate["number"])
                    inbox = candidate
                if orphan:
                    found = decision_inbox.find_card(repo, number, plan_id, inbox_entries)
                    if not found or found["id"] != orphan["id"]:
                        raise ValueError("orphan card changed during recovery")
                card = decision_inbox.ensure_card(repo, inbox, issue, plan, plan_id, entries, inbox_entries)
                result = reconcile_card(repo, number, plan, published, entries, inbox_entries, card, inbox["number"])
                assignable, answered = result is True, result is not False
                if result is False:
                    waiting.append((issue, card))
            else:
                answer = legacy_answer(repo, number, entries, plan, published, legacy)
                remind(number, entries, plan_id, legacy, answer)
                assignable = answer and answer.choice in ("A", "B", "C", "recommendation")
                answered = assignable or (answer and answer.choice == "reject")
                if reconcile and answer and answer.kind in ("reaction", "ambiguous"):
                    acknowledge_reaction(number, entries, plan_id, (answer.choice, answer.event_id, answer.content),
                                         enabled, assigned)
            labels = live_labels(repo, number)
            if not labels:
                continue
            update_labels(repo, number, labels, answered)
            if answered and "factory:parked" in labels:
                unparked = unpark_answered(repo, number, plan_id, identifier(legacy or card), entries,
                                           inbox_number=None if legacy else inbox["number"])
            else:
                unparked = "factory:parked" not in labels
            if not tick and reconcile and assignable and enabled and unparked and not assigned and "plan:posted" in labels:
                dispatch_candidates.append(number)
        except json.JSONDecodeError:
            print(f"Decision follow-up read failed for issue #{number}.", file=sys.stderr)
            skip(number)
        except ValueError:
            try:
                restore_waiting(repo, number)
            except (KeyError, TypeError, ValueError, RuntimeError, subprocess.SubprocessError):
                pass
            print(f"Invalid decision evidence for issue #{number}.", file=sys.stderr)
            skip(number, "decision_invalid")
        except (AttributeError, KeyError, OSError, TypeError, RuntimeError, subprocess.SubprocessError):
            print(f"Decision follow-up failed for issue #{number}.", file=sys.stderr)
            skip(number)
    if inbox:
        decision_inbox.notify(repo, inbox, waiting, inbox_entries)
    for number in dispatch_candidates:
        try:
            labels = live_labels(repo, number)
            if {"plan:posted", "decision:made"} <= labels and not labels & {"factory:parked", "needs:decision"}:
                run("workflow", "run", "factory-assign.yml", "--repo", repo, "--ref", "main")
                break
        except (KeyError, OSError, TypeError, ValueError, RuntimeError, subprocess.SubprocessError):
            skip(number)
    if skipped and not tick:
        raise ValueError("one or more decision follow-ups failed")


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, RuntimeError, TypeError, ValueError, subprocess.SubprocessError):
        print("Decision processing failed; inspect the run status.", file=sys.stderr)
        sys.exit(1)
    finally:
        transport.output()
