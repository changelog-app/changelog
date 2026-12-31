"""What the owner decided already, so that a plan with the privacy box doesn't ask him again (owner 2026-12-31, ADR 0014).

The plan quotes his words for each privacy point (`Plan.decided`). Here the quotes are proven to be his. In doubt they aren't, and the plan asks.
Never his: the idea's own text (every idea would decide its own privacy), factory calls, a comment that quotes someone or strikes words out, a bare answer.
"""

from itertools import takewhile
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
# An ADR also says what the factory chose. His part names him with a date, or with a link to his answer. On its words alone.
RECORD = re.compile(r"\bowner (?:(?:decisions?|answer|choice|chose|approval|direction|request) (?:\w+ ){0,6}?)?(?:20\d\d \d\d \d\d|https github com)\b")
# Cut anywhere, his words can say the opposite: a list without the "Do not:" above it, an answer without its question. So only a whole passage
# counts. It ends at a blank line after a full stop, unless that was a heading or a list goes on.
END = re.compile(r"""(?m)^(?!\#)[^\n]*[.!]["'”’)\]*_`]*[ \t]*\n[ \t]*\n(?!\s*(?:[-*+]|\d+[.)])\s|\n*[ \t]{2,}\S)""")
LINE = re.compile(r"(?m)^Owner decisions this plan relies on: (.+)$")
BLAME = """query($owner:String!,$name:String!,$path:String!){repository(owner:$owner,name:$name){ref(qualifiedName:"refs/heads/main"){target{
... on Commit{file(path:$path){object{... on Blob{text isTruncated}}} blame(path:$path){ranges{startingLine endingLine commit{
author{user{databaseId}} associatedPullRequests(first:10){nodes{mergedAt author{... on User{databaseId}}}}}}}}}}}}"""


def plain(text):
    """Without what the plan's way to the issue may change: markup, line breaks, the kind of quotation mark. Signs stay: ❌ says no."""
    return " ".join(re.sub(r"[*_`#\\]", "", text.translate(str.maketrans("“”‘’", "\"\"''"))).split())


def passages(text):
    """[(number of its first line, passage)]"""
    cuts = [0, *(m.end() for m in END.finditer(text)), len(text)]
    return [(text.count("\n", 0, start) + 1, text[start:end]) for start, end in zip(cuts, cuts[1:])]


def among(quote, found):
    """The passage that this is, word for word, or None. A question decides nothing, and `Yes, both.` nobody can read alone."""
    return next((p for p in found if len(plain(quote).split()) > 2 and plain(quote) == plain(p[1]) and not re.search(r"\?\W*$", p[1])), None)


def his():
    return owner_id(lambda login: api(f"users/{login}"))


def said(repo, number, published, one, comments):
    """His own unedited comment on this idea, older than the plan, has this passage."""
    for c in comments:
        if (one.source == f"https://github.com/{repo}/issues/{number}#issuecomment-{c['id']}" and owner(c) and c["user"].get("id") == his()
                and c["issue_url"] == f"https://api.github.com/repos/{repo}/issues/{number}" and immutable(c)
                and timestamp(c["created_at"]) < timestamp(published["created_at"])
                and decides(c["body"]) and parse_answer(c["body"]) == "custom" and not re.search(r"(?m)^[ \t]*>|~~", c["body"])):
            return among(one.quote, takewhile(lambda p: not CALL.search(p[1]), passages(c["body"].replace("\r", "")))) is not None
    return False


def recorded(repo, published, one):
    """An ADR on `main` records it as his, and each of these lines came with a pull request of his, merged before the plan. A build's own
    lines don't count: it could write there that he decided."""
    if not (ROOT / one.source).is_file() or CALL.search(one.quote) or not RECORD.search(" ".join(re.findall(r"[^\W_]+", one.quote.casefold()))):
        return False
    org, name = repo.split("/")
    main = json.loads(run("api", "graphql", "-f", f"query={BLAME}", "-f", f"owner={org}", "-f", f"name={name}", "-f", f"path={one.source}")
                      )["data"]["repository"]["ref"]["target"]
    text = main["file"]["object"]
    first, passage = not text["isTruncated"] and among(one.quote, passages(text["text"])) or (0, "")
    lines, me = {n for n, line in enumerate(passage.split("\n"), first) if line.strip()}, his()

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
    """Something the plan relies on was changed or removed since. For the start of a build: it reads his newer comments, not old ones."""
    def still(path, quote):
        return (ROOT / path).is_file() and among(quote, passages((ROOT / path).read_text(encoding="utf-8")))
    return not all(still(one.source, one.quote) if ADR.fullmatch(one.source) else said(repo, number, published, one, comments) for one in plan.decided)
