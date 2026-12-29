"""An idea merged only in part (owner 2026-12-29, ADR 0023). It stays open, nothing is filed: one comment on it says what is
missing, a person starts the Mac builder on it again and closes it once nothing is left."""

import re

from . import review
from .owner_identity import APP_ID, is_owner
from .watchdog import BOT_ID, COPILOT_ID, PART, api, write_json

MARK = "<!-- factory-part:v1:{}:{}:"
MISSING = re.compile(r"[^A-Za-z]*(?:M(?i:issing)(?![A-Za-z])|missing\W*:)\W*(.*)")  # Like `mac_builder.described`.
ERRORS = (OSError, KeyError, TypeError, ValueError, RuntimeError)


def ours(user):
    """Their descriptions reach the builder. A stranger could still edit the one of a merged pull request."""
    return bool(user) and (is_owner(user) or user.get("id") in (APP_ID, COPILOT_ID))


def planned(comments):
    """When the newest plan was posted. What merged before went into it."""
    return max((c["created_at"] for c in comments if review.bot(c) and c["body"].startswith("Factory plan (v1)")), default="")


def merged(timeline, number, repo, since):
    """Pull requests of this repository that delivered only a part of the idea after `since`, oldest first."""
    found = {}
    for event in timeline:
        pull = (event.get("source") or {}).get("issue") or {}
        when = (pull.get("pull_request") or {}).get("merged_at") or ""
        if (when > since and pull["repository"]["full_name"] == repo and ours(pull["user"])
                and str(number) in PART.findall(pull["body"] or "")):
            found[pull["number"]] = when
    return sorted(found, key=found.get)


def own_words(body):
    """What the pull request itself calls missing: the rest of that line with its wrapped lines, or the paragraph or list below it."""
    lines = iter((body or "").splitlines())
    for line in lines:
        if match := MISSING.fullmatch(line):
            found = [match[1]] if match[1] else []
            for line in lines:
                if line.lstrip().startswith(("#", "```")) or found and (not line.strip() or match[1] and re.match(r"\s*[-*>] ", line)):
                    break
                found += [line] if line.strip() else []
            return " ".join(found)
    return ""


def left(pull, comments, number):
    """(state, what is missing, link to the review): the newest review of the merged version, and the pull request's own words."""
    head, own = pull["head"]["sha"], own_words(pull["body"])
    mine = [c for c in comments if (v := review.verdict(c)) and v[0] == head]
    state, said, url = "", [], ""
    if mine:
        body, url = mine[-1]["body"], mine[-1]["html_url"]
        state = (review.delivery(body) or {}).get(number, "inconclusive")
        said = [text for n, _, text in review.entries(body) or () if n == number and text] or [line[2:] for line in review.must_fix(body)]
        if state == "complete" and (own or any(review.bot(c) and c["body"] == review.partial_mark(head, mine[-1]) for c in comments)):
            state = "inconclusive"
    # The bot repeats this: no mention, no marker, and no first line of a plan or review (`decisions.verified_plan`).
    said = [" ".join(text.replace("@", "").replace("<!", "‹!").replace("(v1)", "(v 1)").split()).lstrip("—–-:,. ")[:600] for text in [*said, own]]
    return state, list(dict.fromkeys(filter(None, said))), url


def note(repo, idea, pull, comments):
    number, n = idea["number"], pull["number"]
    state, said, url = left(pull, comments, number)
    what = (f"[Its review]({url}) found nothing missing." if state == "complete" else
            f"What is missing, from {f'[its review]({url})' if url else 'its review'} and its description:\n\n" + "\n".join(
                f"> - {text}" for text in said) if said else
            f"[Its review]({url}) doesn't say what is missing." if url else "Its final version has no review that says what is missing.")
    copilot = ("Unassign Copilot first, or the builder takes the idea for Copilot's work. "
               if any(a["id"] == COPILOT_ID for a in idea["assignees"]) else "")
    return (f"#{n} is merged. Its description calls it a part of this idea, so the idea stays open, and ideas that wait for it keep waiting.\n\n{what}\n\n"
            f"Nothing builds the rest by itself. {copilot}To build it, open [Actions > Mac builder pilot](https://github.com/{repo}/actions/workflows/"
            f"mac-builder.yml), choose **Run workflow** and type only the idea's number, {number}. The builder gets the same plan and what "
            "is missing.\n\nThe next part won't close the idea by itself either, because its review sees only what that part changes. Close the "
            f"idea by hand once nothing is missing.\n\n{MARK.format(number, n)}{state or 'unknown'} -->")


def tell(repo):
    """The newest merges that delivered a part: one comment per part on its open idea, the newest merge last (`Flow.step` reads that one)."""
    root, told = f"repos/{repo}", []
    if api(f"{root}/issues?labels=factory%3Ahalt&state=open&per_page=1"):  # A privacy stop: repeat nobody's words.
        return told
    for pull in sorted(api(f"{root}/pulls?state=closed&base=main&sort=updated&direction=desc&per_page=100"), key=lambda p: p["merged_at"] or ""):
        for number in sorted({int(m) for m in PART.findall(pull["body"] or "")}) if pull["merged_at"] and ours(pull["user"]) else ():
            try:
                idea = api(f"{root}/issues/{number}")
                if idea["state"] != "open" or "pull_request" in idea:
                    continue
                said = api(f"{root}/issues/{number}/comments?per_page=100", paginate=True)
                mark = MARK.format(number, pull["number"])
                if not "" < planned(said) < pull["merged_at"] or any((c["user"] or {}).get("id") == BOT_ID and mark in c["body"] for c in said):
                    continue
                reviews = api(f"{root}/issues/{pull['number']}/comments?per_page=100", paginate=True)
                write_json(f"{root}/issues/{number}/comments", "POST", {"body": note(repo, idea, pull, reviews)})
                told.append(number)
            except ERRORS:  # A wrong number in one description hides no other idea.
                print(f"::warning::Couldn't say on #{number} what #{pull['number']} left open.")
    return told
