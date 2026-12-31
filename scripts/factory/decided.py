"""What the owner decided already, so that a plan with the privacy box doesn't ask him again (owner 2026-12-31, ADR 0014).

The plan quotes his words for each privacy point (`Plan.decided`). Here the quotes are proven to be his. In doubt they aren't, and the plan asks.
Never his: the idea's own text (every idea would decide its own privacy), factory calls, what he quotes, a bare letter.
"""

from bisect import bisect_left
import json
import re

from scripts.factory.decisions import immutable, owner, parse_answer, timestamp
from scripts.factory.owner_identity import owner_id
from scripts.factory.planner import ROOT, InvalidPlan, PlanReason, critic_ran
from scripts.factory.review import decides
from scripts.factory.watchdog import api, run


ADR = re.compile(r"docs/decisions/\d{4}-[a-z0-9-]+\.md")
# From here on a comment of his account is the factory's call (`decisions.NOTES`), also below his own words (#938).
CALL = re.compile(r"(?i)decided by (?:the )?factory|summary for the build")
# An ADR also says what the factory chose. His part names him with a date, or with a link to his answer. On `words`, joined.
RECORD = re.compile(r"\bowner (?:(?:decisions?|answer|choice|chose|approval|direction|request) (?:\w+ ){0,6}?)?(?:20\d\d \d\d \d\d|https github com)\b")
WORD = re.compile(r"[^\W_]+")
# Where a sentence can begin: a paragraph, list item or heading, after a full stop, after `(from chat):`. Not at a mere line break.
START = re.compile(r"""\n[ \t]*\n|\n[ \t]*(?=(?:[-*+]|\d+[.)]|\#+)[ \t])|[.!?]["'”’)\]*_`]*(?=\s)|\(from chat\)[:,]""")
LINE = re.compile(r"(?m)^Owner decisions this plan relies on: (.+)$")
BLAME = """query($owner:String!,$name:String!,$path:String!){repository(owner:$owner,name:$name){ref(qualifiedName:"refs/heads/main"){target{
... on Commit{file(path:$path){object{... on Blob{text isTruncated}}} blame(path:$path){ranges{startingLine endingLine commit{
author{user{databaseId}} associatedPullRequests(first:10){nodes{mergedAt author{... on User{databaseId}}}}}}}}}}}}"""


def words(text):
    return [word.casefold() for word in WORD.findall(text)]


def found(quote, text):
    """Numbers of the lines that have these words, all of them in this order, in whole sentences: without its "never" one says the opposite.
    Markup and line breaks don't matter."""
    want, have, at = words(quote), words(text), [m.start() for m in WORD.finditer(text)]
    edges = {0, len(have), *(bisect_left(at, m.end()) for m in START.finditer(text))}
    for i in sorted(edges) if len(want) > 2 else ():
        if have[i:i + len(want)] == want and i + len(want) in edges:
            return {text.count("\n", 0, place) + 1 for place in at[i:i + len(want)]}
    return set()


def his():
    return owner_id(lambda login: api(f"users/{login}"))


def said(repo, number, published, one, comments):
    """His own unedited comment on this idea, older than the plan, has these words."""
    for c in comments:
        if (one.source == f"https://github.com/{repo}/issues/{number}#issuecomment-{c['id']}" and owner(c) and c["user"].get("id") == his()
                and c["issue_url"] == f"https://api.github.com/repos/{repo}/issues/{number}" and immutable(c)
                and timestamp(c["created_at"]) < timestamp(published["created_at"])
                and decides(c["body"]) and parse_answer(c["body"]) == "custom"):
            return bool(found(one.quote, re.sub(r"(?m)^[ \t]*>.*$", "", CALL.split(c["body"].replace("\r", ""))[0])))
    return False


def recorded(repo, published, one):
    """An ADR on `main` records it as his, and each of these lines came with a pull request of his, merged before the plan. A build's own
    lines don't count: it could write there that he decided."""
    if not (ROOT / one.source).is_file() or CALL.search(one.quote) or not RECORD.search(" ".join(words(one.quote))):
        return False
    org, name = repo.split("/")
    main = json.loads(run("api", "graphql", "-f", f"query={BLAME}", "-f", f"owner={org}", "-f", f"name={name}", "-f", f"path={one.source}")
                      )["data"]["repository"]["ref"]["target"]
    text = main["file"]["object"]
    lines, me = found(one.quote, text["text"]) if not text["isTruncated"] else set(), his()

    def own(commit):
        pulls = commit["associatedPullRequests"]["nodes"]
        return ((commit["author"]["user"] or {}).get("databaseId") == me and bool(pulls) and all(
            (p["author"] or {}).get("databaseId") == me and p["mergedAt"] and timestamp(p["mergedAt"]) < timestamp(published["created_at"])
            for p in pulls))
    return bool(lines) and lines <= {n for r in main["blame"]["ranges"] if own(r["commit"]) for n in range(r["startingLine"], r["endingLine"] + 1)}


def check(repo, number, published, plan):
    """Before a plan is published. It also has to show people the decisions, and its critic looks for a point none of them covers."""
    if not plan.decided:
        return
    comments = api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
    for one in plan.decided:
        if not (recorded(repo, published, one) if ADR.fullmatch(one.source) else said(repo, number, published, one, comments)):
            raise InvalidPlan(PlanReason.DECIDED_SOURCE)
    shown = LINE.findall(published["body"])
    links = {f"https://github.com/{repo}/blob/main/{one.source}" if ADR.fullmatch(one.source) else one.source for one in plan.decided}
    if len(shown) != 1 or not links <= set(re.findall(r"\]\(([^()\s]+)\)", shown[0])) or not critic_ran(published["body"]):
        raise InvalidPlan(PlanReason.DECIDED_LINE)


def withdrawn(repo, number, published, plan, comments):
    """He changed or removed a comment since that the plan relies on. For the start of a build: it reads his newer comments, not old ones."""
    return any(not ADR.fullmatch(one.source) and not said(repo, number, published, one, comments) for one in plan.decided)
