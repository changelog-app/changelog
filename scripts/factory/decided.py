"""What the owner decided already, so that a plan with the privacy box doesn't ask him again (owner 2026-12-31, ADR 0014).

The plan names for each privacy point his comment on the idea that settles it (`Plan.decided`). Here the comment is proven to be his and to name
that point. What it means, and whether a point is missing, the plan critic judges, with his comments in full. In doubt one doesn't count: the plan asks.
"""

from itertools import takewhile
import re

from scripts.factory.decisions import immutable, owner, timestamp
from scripts.factory.owner_identity import owner_id
from scripts.factory.planner import InvalidPlan, PlanReason, critic_ran
from scripts.factory.review import decides
from scripts.factory.watchdog import api


# From here on a comment of his account is the factory's call (`decisions.NOTES`), also below his own words (#938).
CALL = re.compile(r"(?i)decided by (?:the )?factory|summary for the build")
# Words in his comment that may be someone else's, or taken back: code (indented too), a quote, struck out, HTML.
FOREIGN = re.compile(r"(?mi) {4}|\t|```|^ *(?:(?:[-*+]|\d+[.)]) +)*>|~~|~\S(?:[^~]*\S)?~|<[/!a-z]")
# What a text is about: its words of five letters or more, without those of asking, agreeing and pointing, which any answer has.
TOPIC = re.compile(r"\b(?!(?:owner|answer|question|option|recommend|suggest|propos|agree|approv|confirm|deci[ds]|every|exact|thank)\w*|(?:about|above|after|"
                   r"again|ahead|before|below|correct|could|first|great|looks?|other|perfect|please|right|second|should|sounds?|still|their|there|these|thing|"
                   r"think|third|those|today|where|which|while|whole|would)s?\b)[^\W\d_]{5,}")
LINE = re.compile(r"(?m)^Owner decisions this plan relies on: ([^<\n]+)$")
LINK = re.compile(r"(?<![!\\`])\[[^\]]*\w[^\]]*\]\(([^()\s]+)\)")


def own(text):
    """His part of a comment: the paragraphs above the factory's."""
    return "\n\n".join(takewhile(lambda part: not CALL.search(" ".join(re.findall(r"\w+", part))), re.split(r"\n\s*\n", text)))


def topics(text):
    return set(TOPIC.findall(text.casefold()))


def settles(repo, number, published, point, source, comments):
    """His own unedited comment on this idea, older than the plan. It names itself what the point is about, with two words: `yes for both` and
    `sounds good, go ahead` don't, also if the plan repeats them behind a colon. A question decides nothing."""
    for c in comments:
        if (source == f"https://github.com/{repo}/issues/{number}#issuecomment-{c['id']}" and owner(c)
                and c["user"].get("id") == owner_id(lambda login: api(f"users/{login}"))
                and c["issue_url"] == f"https://api.github.com/repos/{repo}/issues/{number}" and immutable(c)
                and timestamp(c["created_at"]) < timestamp(published["created_at"])):
            body = "\n".join((c["body"] or "").splitlines())  # GitHub's page writes `\r\n`.
            text = re.sub(r"https?://[^\s()\[\]]+|[*_`\\]", "", body)
            his = own(text)
            return (not FOREIGN.search(body) and decides(text.casefold()) and not re.search(r"\?\W*(?:\(from chat\)\W*)?$", his)
                    and len(topics(point.partition(":")[0]) & topics(his)) > 1)
    return False


def check(repo, number, published, plan):
    """Before a plan is published. It also has to show people the decisions, and its critic has to have looked for a point without one."""
    if not plan.decided:
        return
    comments = api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
    if withdrawn(repo, number, published, plan, comments):
        raise InvalidPlan(PlanReason.DECIDED_SOURCE)
    shown = LINE.findall(published["body"])
    if len(shown) != 1 or not {source for _, source in plan.decided} <= set(LINK.findall(shown[0])) or not critic_ran(published["body"]):
        raise InvalidPlan(PlanReason.DECIDED_LINE)


def withdrawn(repo, number, published, plan, comments):
    """A comment the plan relies on doesn't count, or not anymore: he changed or removed it. A build reads only his newer ones."""
    return not all(settles(repo, number, published, point, source, comments) for point, source in plan.decided)
