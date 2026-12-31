"""Newest processed build → Apple's beta review → one external TestFlight group (testflight-external.yml).

Owner 2026-12-31 (from chat): friends get every build like internal testers do. Off until the `testflight` environment
variable TESTFLIGHT_EXTERNAL_GROUP names their group.
send: one look at App Store Connect, at most one submission, no waiting: a build still processing, one still in review or
      a used-up daily limit is for the next run, which takes the newest build then. Prints one line, never the group's
      name, a key or a tester. Outputs `state` (a key of PROBLEMS, `ok`, empty = can't tell now) with its `build`, and
      `review`, Apple's newest finished review: `approved`, the number of a rejected build, or empty. Apart from `state`,
      because a newer build is often in review or ready by then.
tell: own step, without Apple's key. One owner issue per problem and build, none while the same problem has an open one;
      closes it once solved.
Reads groups, builds and their states; writes one build's review submission, group, notification and What to Test. Never
asks Apple for testers. Never exits non-zero: a red run would show on `main`, and the next run tries again anyway.
"""

from datetime import datetime, timezone
import json
import os
import re
import sys
import tempfile
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from scripts import testflight_sync_gate as gate
from scripts.factory.watchdog import BOT_ID, api, write_json

APPLE = "https://api.appstoreconnect.apple.com/v1/"
WHAT_TO_TEST = ("This is the newest version of Changelog. Use it the way you normally would. If something looks wrong or "
                "confusing, take a screenshot and send it as feedback from TestFlight.")
IN_REVIEW = ("WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW")
APPROVED = ("BETA_APPROVED", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING")
REJECTED = "BETA_REJECTED"
UNUSABLE = (None, "PROCESSING", "PROCESSING_EXCEPTION", "EXPIRED", "NOT_APPLICABLE")
# Apple documents no codes for a refused submission. These are from recorded answers in public projects (rorkai/App-Store-
# Connect-CLI, fastlane). An unknown one is `refused`: told once, with the code in the log.
NO_INFORMATION = ("MISSING_BETA_APP_DESCRIPTION", "MISSING_REQUIRED_DATA")

TESTFLIGHT = "App Store Connect > Apps > Changelog > TestFlight"
PROBLEMS = {
    "no-group": ("TestFlight: the group for your friends wasn't found", f"""\
Your friends didn't get {{build}}. No group under **External Testing** has the name in `TESTFLIGHT_EXTERNAL_GROUP`.

Compare the group's name in {TESTFLIGHT} with the variable in GitHub > Settings > Environments > `testflight`. They have \
to match exactly, including capital letters. A group under Internal Testing doesn't count."""),
    "two-groups": ("TestFlight: two external groups have the same name", f"""\
Your friends didn't get {{build}}. More than one group under **External Testing** has the name in \
`TESTFLIGHT_EXTERNAL_GROUP`, so the factory can't tell which one you mean.

Open {TESTFLIGHT} and rename or delete the one you don't need."""),
    "information": ("TestFlight: fill in Test Information for Apple's review", f"""\
Apple won't review {{build}} for your friends yet because Test Information is incomplete. Apple doesn't always say which \
field is missing.

Open {TESTFLIGHT} > Test Information. Fill in Beta App Description, Feedback Email and the review contact's first name, \
last name, phone and email, then save."""),
    "rejected": ("TestFlight: Apple rejected a build for your friends", """\
Apple rejected {build}. Your friends keep the build they have.

Open App Store Connect > Apps > Changelog > App Review to read why. If Apple asks something or wants different Test \
Information, answer it there. If the app has to change, open an idea for it. Newer builds go to Apple by themselves."""),
    "refused": ("TestFlight: Apple didn't accept a build for your friends", f"""\
Apple didn't accept {{build}} and gave a reason the factory doesn't know. It's in the log of [this run]({{run}}).

Open App Store Connect and accept any agreement it asks you to sign. If there is none, open {TESTFLIGHT}, pick the build \
and add it to your friends' group by hand. Apple shows the reason there."""),
}
SOLVED = {"rejected": "It closes this issue when Apple approves a build."}
MARK = "<!-- testflight-external:v1:{}:{} -->"
SEEN = re.compile(r"<!-- testflight-external:v1:([a-z-]+):(\S+) -->\Z")


class Refused(Exception):
    def __init__(self, status, codes):
        super().__init__(status)
        self.status, self.codes = status, codes


def connect(token):
    def call(method, path, body=None):
        request = Request(APPLE + path, method=method, data=None if body is None else json.dumps({"data": body}).encode(),
                          headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
        try:
            with urlopen(request, timeout=60) as response:
                raw = response.read()
        except HTTPError as error:
            try:
                with error:
                    codes = [e["code"] for e in json.loads(error.read())["errors"]]
            except (ValueError, KeyError, TypeError):
                codes = []
            raise Refused(error.code, [c for c in codes if re.fullmatch(r"[A-Z0-9_.]{1,100}", str(c))]) from None
        return json.loads(raw) if raw else {}
    return call


def app_id(call):
    apps = call("GET", "apps?" + urlencode({"filter[bundleId]": gate.BUNDLE_ID, "fields[apps]": "bundleId"}))["data"]
    [app] = [a["id"] for a in apps if a["attributes"]["bundleId"] == gate.BUNDLE_ID]
    return app


def builds(call, **filters):
    """Newest first."""
    page = call("GET", "builds?" + urlencode({
        "sort": "-uploadedDate", "limit": 200, "include": "buildBetaDetail",
        "fields[builds]": "version,uploadedDate,buildBetaDetail",
        "fields[buildBetaDetails]": "externalBuildState,autoNotifyEnabled"} | filters))
    details = {d["id"]: d["attributes"] for d in page.get("included", []) if d["type"] == "buildBetaDetails"}
    rows = []
    for b in page["data"]:
        detail = (b["relationships"]["buildBetaDetail"].get("data") or {}).get("id")
        beta = details.get(detail, {})
        rows.append({"id": b["id"], "number": b["attributes"]["version"], "detail": detail,
                     "uploaded": datetime.fromisoformat(b["attributes"]["uploadedDate"]),
                     "state": beta.get("externalBuildState"), "notify": beta.get("autoNotifyEnabled")})
    return sorted(rows, key=lambda b: b["uploaded"], reverse=True)


def link(build):
    return {"type": "builds", "id": build["id"]}


def hand_over(call, group, build, submit, add):
    """Submit first (fastlane's order): a build Apple refuses never lands in the group. Each step alone can be redone."""
    if not build["notify"]:
        call("PATCH", f"buildBetaDetails/{build['detail']}",
             {"type": "buildBetaDetails", "id": build["detail"], "attributes": {"autoNotifyEnabled": True}})
    texts = call("GET", f"builds/{build['id']}/betaBuildLocalizations")["data"]
    if not any(t["attributes"].get("whatsNew") for t in texts):
        for t in texts:
            call("PATCH", f"betaBuildLocalizations/{t['id']}",
                 {"type": "betaBuildLocalizations", "id": t["id"], "attributes": {"whatsNew": WHAT_TO_TEST}})
        if not texts:
            call("POST", "betaBuildLocalizations", {
                "type": "betaBuildLocalizations", "attributes": {"locale": "en-US", "whatsNew": WHAT_TO_TEST},
                "relationships": {"build": {"data": link(build)}}})
    if submit:
        call("POST", "betaAppReviewSubmissions",
             {"type": "betaAppReviewSubmissions", "relationships": {"build": {"data": link(build)}}})
    if add:
        call("POST", f"betaGroups/{group}/relationships/builds", [link(build)])


def refusal(error, build="", review=""):
    """What `send` returns when Apple refused."""
    codes = " ".join(error.codes)
    if "ANOTHER_BUILD_IN_REVIEW" in codes:
        return "", build, review, "Apple is still reviewing another build. The newest one goes in once that's over."
    if "SUBMISSION_LIMIT_REACHED" in codes:
        return "", build, review, "Apple takes six builds in 24 hours and has them. The newest one goes in after that."
    if error.status in (401, 408, 429) or error.status >= 500:
        return "", build, review, f"App Store Connect answered {error.status}. The next run tries again."
    if any(code in codes for code in NO_INFORMATION):
        return "information", build, review, f"Test Information is incomplete, so Apple won't review build {build}."
    return "refused", build, review, f"Apple refused: {error.status} {codes or 'without a code'}."


def send(call, app, name):
    """(state, build number, review, line)."""
    # Builds from before 2026-12-31 are INTERNAL_ONLY: no external group takes them.
    rows = builds(call, **{"filter[app]": app, "filter[processingState]": "VALID",
                           "filter[buildAudienceType]": "APP_STORE_ELIGIBLE"})
    usable = [b for b in rows if b["state"] not in UNUSABLE]
    if not usable:
        return "", "", "", "No build is ready for an external group yet. Apple may still be processing it."
    build = next((b for b in usable if b["state"] in IN_REVIEW), usable[0])
    number = build["number"]
    # An expired build hides how its review ended, so an older rejection says nothing about now.
    reviewed = next((b for b in rows if b["state"] in APPROVED + (REJECTED, "EXPIRED")), {"state": "EXPIRED"})
    review = {REJECTED: reviewed.get("number"), "EXPIRED": ""}.get(reviewed["state"], "approved")
    groups = [g["id"] for g in call("GET", "betaGroups?" + urlencode({
        "filter[app]": app, "filter[isInternalGroup]": "false", "fields[betaGroups]": "name", "limit": 200}))["data"]
        if g["attributes"]["name"].strip() == name]
    if len(groups) != 1:
        return ("two-groups" if groups else "no-group", number, review,
                f"{len(groups)} external groups have the name in the variable.")
    [group] = groups
    newest = next(iter(builds(call, **{"filter[betaGroups]": group, "limit": 1})), None)
    inside = newest is not None and newest["id"] == build["id"]
    if newest and not inside and newest["uploaded"] >= build["uploaded"]:
        return "ok", number, review, f"The group already has build {newest['number']}, newer than build {number}."
    if build["state"] == REJECTED:
        return "ok", number, review, f"Apple rejected build {number}. The next build goes in by itself."
    submit = build["state"] not in IN_REVIEW + APPROVED
    if submit or not inside:
        try:
            hand_over(call, group, build, submit, not inside)
        except Refused as error:
            return refusal(error, number, review)
    if build["state"] in APPROVED:
        return "ok", number, review, f"The group has build {number}, approved by Apple."
    return "ok", number, review, f"Build {number} is in the group. Testers get it when Apple approves it."


def tell(repo, state, build, review, now):
    issues = api(f"repos/{repo}/issues?state=all&creator=github-actions%5Bbot%5D&sort=created&direction=desc&per_page=100")
    mine = [(i, seen[1], seen[2]) for i in issues
            if i["user"]["id"] == BOT_ID and (seen := SEEN.search(i.get("body") or ""))]
    for issue, kind, _ in mine:
        # A new build in review doesn't settle a rejection: Apple may reject that one too.
        if issue["state"] == "open" and (review == "approved" if kind == "rejected" else state and kind != state):
            # Without the marker, or a problem that comes back would count as told. One the owner closed keeps it.
            write_json(f"repos/{repo}/issues/{issue['number']}", "PATCH",
                       {"state": "closed", "body": SEEN.sub("", issue["body"]).rstrip()})
    problems = {state: build} if state in PROBLEMS else {}
    if review not in ("", "approved"):
        problems["rejected"] = review
    for problem, of in problems.items():
        key = of or f"{now:%Y-%m}"
        if any(kind == problem and (issue["state"] == "open" or told == key) for issue, kind, told in mine):
            continue
        title, body = PROBLEMS[problem]
        run = "{GITHUB_SERVER_URL}/{GITHUB_REPOSITORY}/actions/runs/{GITHUB_RUN_ID}".format_map(os.environ)
        text = body.format(build=f"build {of}" if of else "the newest build", run=run)
        solved = SOLVED.get(problem, "It sends the newest build and closes this issue once that's done.")
        write_json(f"repos/{repo}/issues", "POST", {
            "title": title, "labels": ["needs:decision"],
            "body": f"{text}\n\nThe factory keeps checking by itself. {solved}\n\n{MARK.format(problem, key)}"})


def main():
    if sys.argv[1:] == ["tell"]:
        return tell(*(os.environ[key] for key in ("GH_REPO", "STATE", "BUILD", "REVIEW")), datetime.now(timezone.utc))
    if sys.argv[1:] != ["send"]:
        raise ValueError("operation")
    name = os.environ.get("TESTFLIGHT_EXTERNAL_GROUP", "").strip()
    if not name:
        print("::notice::Skipped on purpose: TESTFLIGHT_EXTERNAL_GROUP isn't set, so builds go to internal testers only.")
        return
    with tempfile.NamedTemporaryFile("w", suffix=".p8") as key:  # Mode 600. openssl reads the key from a file.
        key.write(os.environ.pop("ASC_KEY_P8") + "\n")
        key.flush()
        call = connect(gate.asc_token(key.name))
    try:
        state, build, review, line = send(call, os.environ.get("ASC_APP_ID") or app_id(call), name)
    except Refused as error:
        state, build, review, line = refusal(error)
    print(f"::notice::{line}" + (f" Apple rejected build {review}." if review not in ("", "approved", build) else ""))
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        out.write(f"state={state}\nbuild={build}\nreview={review}\n")


def run():
    try:
        main()
    except Exception as error:  # The type only: a message could quote a request.
        print(f"::warning::Couldn't finish ({type(error).__name__}). The next run tries again.")


if __name__ == "__main__":
    run()
