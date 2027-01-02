"""Designer rounds (owner 2026-12-21, ADR 0020): routing, role assignment, round posting, factory judge, owner override."""

import base64
from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
from io import StringIO
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.design import pebble_css
from scripts.factory import assignment, design as d, planner_recovery
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

ROOT = Path(__file__).resolve().parents[1]
REPO = "example/changelog"
BOT = {"id": 41898282, "login": "github-actions[bot]"}
OWNER = {"id": 123, "login": "fixture-owner"}
OTHER = {"id": 456, "login": "someone"}
COPILOT = {"id": 198982749, "login": "Copilot"}
SHA = "c" * 40
FORM = ("### Problem\nx\n### Desired outcome\nx\n### Acceptance criteria\nx\n### Sensitive areas\n"
        "- [ ] Data or privacy\n- [ ] Money or billing\n- [ ] Authentication or authorization\n")
FOLDER = "docs/design/mockups/next-feed/r1"
FONT_EXT = re.compile(r"\.(?:ttf|otf|ttc|woff2?|dmg|pkg)\Z", re.I)
FONT_MAGIC = (b"OTTO", b"ttcf", b"wOFF", b"wOF2", b"true", b"\x00\x01\x00\x00", b"xar!")


def font_binary(name, head, tail=b""):
    """Apple SF fonts may only render mockups; this public repo must never carry a font or its installer."""
    return bool(FONT_EXT.search(name)) or head[:4] in FONT_MAGIC or tail[:4] == b"koly"


MAIN_SHA, RUN = "e" * 40, 700


def manifest(k=1, variants=3, baseline=None):
    return json.dumps({"round": k, "changes": "First round.", "variants": [
        {"title": f"Variant {i}", "images": [f"v{i}-light.png", f"v{i}-dark.png"]} for i in range(1, variants + 1)],
        "baseline": baseline or {"run": RUN, "sha": MAIN_SHA, "created_at": "2026-12-21T08:11:45Z", "images": 203},
        "recommend": {"variant": 1, "why": "Variant 1 keeps the flat bands."}})


class Hub:
    """Just enough GitHub for scripts/factory/design.py."""

    def __init__(self):
        self.stamp, self.next_id = 0, 9000
        self.issues, self.comments, self.pulls, self.files, self.timelines, self.contents = {}, {}, {}, {}, {}, {}
        self.blockers, self.writes = {}, []
        self.runs = {RUN: {"id": RUN, "head_branch": "main", "path": ".github/workflows/ci.yml", "conclusion": "success",
                           "head_sha": MAIN_SHA, "created_at": "2026-12-21T08:11:45Z"}}
        self.newest_run = RUN
        self.issue(79, user=BOT, title="Decisions")

    def now(self):
        self.stamp += 1
        return (datetime(2026, 12, 21, 10, tzinfo=timezone.utc) + timedelta(seconds=self.stamp)).strftime("%Y-%m-%dT%H:%M:%SZ")

    def issue(self, n, *labels, user=OWNER, title="Synthetic idea", body=FORM):
        self.issues[n] = {"number": n, "id": 50000 + n, "state": "open", "title": title, "body": body, "user": user,
                          "labels": [{"name": x} for x in labels], "assignees": [], "created_at": self.now()}
        self.comments.setdefault(n, [])
        return self.issues[n]

    def comment(self, n, body, user=OWNER):
        self.next_id += 1
        when = self.now()
        row = {"id": self.next_id, "body": body, "user": user, "created_at": when, "updated_at": when,
               "issue_url": f"https://api.github.com/repos/{REPO}/issues/{n}"}
        self.comments.setdefault(n, []).append(row)
        return row

    def pull(self, n, task, sha=SHA, rounds=None, user=OWNER):
        # Real shape (#534): the owner PAT starts the session, so the owner authors the PR and Copilot is assigned.
        self.pulls[n] = {"number": n, "state": "open", "user": user, "body": f"Design round.\n\n- Fixes #{task}",
                         "labels": [], "base": {"ref": "main"},
                         "head": {"sha": sha, "ref": f"copilot/fix-{n}", "repo": {"full_name": REPO}},
                         "assignees": [OWNER, COPILOT], "draft": True}
        self.comments.setdefault(n, [])
        self.timelines[n] = [{"event": e, "performed_via_github_app": {"id": 1143301}}
                             for e in ("copilot_work_started", "copilot_work_finished")]
        self.files[n] = []
        for k, text in (rounds or {}).items():
            self.add_round(n, k, text, sha)

    def add_round(self, pr, k, text, sha=SHA):
        folder = FOLDER.replace("/r1", f"/r{k}")
        names = re.findall(r'"(v\d+-(?:light|dark)\.png)"', text)
        self.files[pr] += [{"filename": f"{folder}/{x}", "status": "added"} for x in ["round.json", *names]]
        self.contents[(f"{folder}/round.json", sha)] = text

    def labels(self, n):
        return {x["name"] for x in (self.issues.get(n) or self.pulls[n])["labels"]}

    def api(self, path, paginate=False):
        path = path.removeprefix(f"repos/{REPO}/")
        if path == "issues?state=open&per_page=100":
            return [i for i in self.issues.values() if i["state"] == "open"]
        if path == "pulls?state=open&per_page=100":
            return [p for p in self.pulls.values() if p["state"] == "open"]
        if path == "issues?state=open&labels=factory%3Adesign&per_page=100":
            return [i for i in self.issues.values() if i["state"] == "open" and d.TASK in self.labels(i["number"])]
        if m := re.fullmatch(r"actions/runs/(\d+)", path):
            return self.runs[int(m[1])]
        if path == "actions/artifacts?name=quick-log-screenshots&per_page=20":
            return {"artifacts": [{"expired": False, "workflow_run": {"id": self.newest_run, "head_branch": "main"}}]}
        if m := re.fullmatch(r"issues/(\d+)", path):
            return self.issues[int(m[1])]
        if m := re.fullmatch(r"issues/(\d+)/comments\?per_page=100", path):
            return list(self.comments.get(int(m[1]), []))
        if m := re.fullmatch(r"issues/comments/(\d+)", path):
            return next(c for rows in self.comments.values() for c in rows if c["id"] == int(m[1]))
        if m := re.fullmatch(r"issues/(\d+)/timeline\?per_page=100", path):
            return self.timelines.get(int(m[1]), [])
        if m := re.fullmatch(r"issues/(\d+)/dependencies/blocked_by\?per_page=100", path):
            return [{"number": b} for b in self.blockers.get(int(m[1]), [])]
        if m := re.fullmatch(r"pulls/(\d+)/files\?per_page=100", path):
            return self.files[int(m[1])]
        if m := re.fullmatch(r"git/trees/([a-f0-9]{40})\?recursive=1", path):
            return {"truncated": False, "tree": [{"path": p} for p, sha in self.contents if sha == m[1]]}
        if m := re.fullmatch(r"contents/(.+)\?ref=([a-f0-9]{40})", path):
            text = self.contents[(m[1], m[2])]
            return {"encoding": "base64", "path": m[1], "content": base64.b64encode(text.encode()).decode()}
        raise AssertionError(path)

    def write(self, path, method, body):
        path = path.removeprefix(f"repos/{REPO}/")
        self.writes.append((method, path, body))
        if path == "issues" and method == "POST":
            n = max(k for k in self.issues if k != 79) + 1
            task = self.issue(n, *body["labels"], user=BOT, title=body["title"], body=body["body"])
            return json.dumps(task)
        if m := re.fullmatch(r"issues/(\d+)/comments", path):
            return json.dumps(self.comment(int(m[1]), body["body"], user=BOT))
        if m := re.fullmatch(r"issues/(\d+)/labels", path):
            row = self.issues.get(int(m[1])) or self.pulls[int(m[1])]
            row["labels"] += [{"name": x} for x in body["labels"] if x not in self.labels(int(m[1]))]
            return "[]"
        if path == d.REVIEW + "/dispatches":
            return ""
        if m := re.fullmatch(r"issues/(\d+)/dependencies/blocked_by", path):
            task = next(i for i in self.issues.values() if i["id"] == body["issue_id"])
            self.blockers.setdefault(int(m[1]), []).append(task["number"])
            return "{}"
        raise AssertionError(path)

    def run(self, *args, allowed=(0,)):
        method, path = args[2], args[3].removeprefix(f"repos/{REPO}/")
        self.writes.append((method, path, None))
        if path == "labels":
            assert allowed == (0, 1)  # Existing label (422) is fine.
            return "{}"
        if m := re.fullmatch(r"issues/comments/(\d+)", path):
            for rows in self.comments.values():
                rows[:] = [c for c in rows if c["id"] != int(m[1])]
            return ""
        m = re.fullmatch(r"issues/(\d+)/labels/(.+)", path)
        row = self.issues[int(m[1])]
        row["labels"] = [x for x in row["labels"] if x["name"] != m[2].replace("%3A", ":")]
        return ""


class DesignTests(unittest.TestCase):
    def setUp(self):
        self.hub = Hub()
        self.enterContext(patch.dict(os.environ, FACTORY_OWNER_LOGIN="fixture-owner"))
        for name, fn in (("api", self.hub.api), ("write_json", self.hub.write), ("run", self.hub.run),
                         ("now", lambda: d.stamp(self.hub.now()))):
            self.enterContext(patch.object(d, name, fn))

    def reconcile(self):
        with redirect_stdout(StringIO()) as out:
            actions = d.reconcile(REPO, frozenset({"fixture-owner"}), "gpt-6.3-astra")
        self.assertNotIn("::warning::", out.getvalue())
        return actions

    def started(self):
        """Idea #10 with its design task #11, Copilot assigned, and its docs PR #12."""
        self.hub.issue(10, d.NEEDED)
        self.assertEqual(self.reconcile(), [{"kind": "assign", "issue": 11, "idea": 10, "model": "gpt-6.3-astra"}])
        self.hub.issues[11]["assignees"] = [COPILOT]
        return self.hub.issues[11]

    def posted(self, variants=3, k=1):
        self.started()
        self.hub.pull(12, 11, rounds={k: manifest(k=k, variants=variants)})
        self.assertEqual(self.reconcile(), [])
        return next(c for c in self.hub.comments[10] if "factory-design-round:v1" in c["body"])

    def test_needed_idea_gets_a_blocking_task_and_the_designer_model(self):
        task = self.started()
        self.assertEqual(d.task_idea(task), 10)
        self.assertEqual(self.hub.labels(11), {d.TASK})
        self.assertEqual(self.hub.blockers[10], [11])  # Native blocker: planner and builder wait for the merge.
        self.assertEqual(self.hub.labels(10), {d.ITERATING})
        self.assertEqual(self.reconcile(), [])  # Assigned: nothing to redo.
        models = lambda *args: subprocess.check_output(  # noqa: E731
            ["ruby", "scripts/factory/models.rb", ".github/factory/models.yml", *args], cwd=ROOT, text=True)
        # The daily bump moves the astra pin; the designer must follow it.
        self.assertEqual(models("designer").strip(), json.loads(models("--families"))["astra"])

    def test_designer_hears_what_lands_before_the_idea(self):
        self.hub.issue(8, "plan:posted")
        self.hub.issue(9)
        task = self.started()
        self.assertIn("Lands before #10, in this order: #8. ", task["body"])
        self.assertEqual(d.task_idea(task), 10)

    def test_only_admitted_unheld_ideas_start_and_at_most_two_at_once(self):
        self.hub.issue(10, d.NEEDED, user=OTHER)
        self.hub.issue(11, d.NEEDED, "factory:parked")
        for n in (12, 13, 14):
            self.hub.issue(n, d.NEEDED)
        self.assertEqual([a["idea"] for a in self.reconcile()], [12, 13])
        self.assertEqual([a["idea"] for a in self.reconcile() if a["kind"] == "assign"], [12, 13])  # Retried, not new.

    def test_copilot_authored_design_pr_binds_too(self):
        self.started()
        self.hub.pull(12, 11, rounds={1: manifest()}, user=COPILOT)
        self.hub.pulls[12]["assignees"] = []
        self.reconcile()
        self.assertEqual(d.binding(self.hub.comments[12]), (11, 10))
        self.assertTrue(any("factory-design-round:v1:10:1:12" in c["body"] for c in self.hub.comments[10]))

    def test_round_posts_on_the_idea_without_a_mention_and_asks_the_factory_judge(self):
        # Owner 2026-12-22: the factory picks; the round on the idea is an FYI.
        found = self.posted()
        body = found["body"]
        self.assertTrue(body.startswith("Design round 1 is ready. What changed: First round."))
        self.assertNotIn("@", body)
        self.assertIn("Drawn on the real app from main eeeeeee (2026-12-21).", body)
        self.assertNotIn("changed since", body)
        self.assertIn(f'<img src="https://raw.githubusercontent.com/{REPO}/{SHA}/{FOLDER}/v3-dark.png" width="180"', body)
        self.assertIn("reply `approved 2` with its number", body)
        self.assertFalse(self.hub.comments.get(79))
        self.assertEqual(self.hub.labels(12), {d.TASK})
        self.assertEqual([c["body"] for c in self.hub.comments[12] if c["body"] == d.JUDGE.format(SHA)],
                         [d.JUDGE.format(SHA)])
        dispatch = [b for m, p, b in self.hub.writes if p == d.REVIEW + "/dispatches"]
        self.assertEqual([(b["inputs"]["pr_number"], b["inputs"]["head_sha"], b["inputs"]["mode"]) for b in dispatch],
                         [("12", SHA, "design")])
        self.reconcile()
        self.assertEqual(sum("factory-design-round:v1" in c["body"] for c in self.hub.comments[10]), 1)
        self.assertEqual(sum(p == d.REVIEW + "/dispatches" for _, p, _ in self.hub.writes), 1)  # Once per head.
        self.assertEqual(d.binding(self.hub.comments[12]), (11, 10))
        self.assertEqual(sum("factory-design-pr:v1" in c["body"] for c in self.hub.comments[12]), 1)

    def test_round_one_draws_three_variants_later_rounds_one_to_three(self):
        present = {f"{FOLDER.replace('/r1', f'/r{k}')}/v{i}-{m}.png" for k in (1, 2) for i in range(1, 5)
                   for m in ("light", "dark")}
        for k, count, ok in ((1, 3, True), (1, 2, False), (1, 1, False), (2, 1, True), (2, 3, True), (2, 4, False)):
            with self.subTest(k=k, count=count):
                folder = FOLDER.replace("/r1", f"/r{k}")
                if ok:
                    self.assertEqual(len(d.manifest(manifest(k=k, variants=count), k, folder, present)["variants"]), count)
                else:
                    with self.assertRaises(d.Invalid) as error:
                        d.manifest(manifest(k=k, variants=count), k, folder, present)
                    self.assertEqual(str(error.exception), "bad_variants")

    def test_round_names_its_real_app_baseline_and_flags_a_stale_one(self):
        # Owner on #528: "the title/chrome does not resemble the real app". Rounds are drawn on main CI screenshots.
        self.started()
        self.hub.newest_run = RUN + 5
        self.hub.pull(12, 11, rounds={1: manifest()})
        self.reconcile()
        body = next(c["body"] for c in self.hub.comments[10] if "factory-design-round:v1" in c["body"])
        self.assertIn("The app's screens changed since; the next round redraws on the newest ones.", body)
        self.hub.add_round(12, 2, manifest(k=2, baseline="unavailable"))
        self.reconcile()
        body = [c["body"] for c in self.hub.comments[10] if "factory-design-round:v1" in c["body"]][-1]
        self.assertIn("Not drawn on real app screens: none were available this round.", body)

    def test_a_baseline_that_is_not_a_green_main_run_asks_for_a_fix(self):
        self.started()
        self.hub.runs[RUN + 1] = self.hub.runs[RUN] | {"id": RUN + 1, "head_branch": "feat/x"}
        for source in ({"run": RUN + 1, "sha": MAIN_SHA}, {"run": RUN, "sha": "f" * 40}, {"run": "700", "sha": MAIN_SHA},
                       {"sha": MAIN_SHA}, "none"):
            with self.subTest(source=source):
                self.hub.comments[12] = []
                self.hub.pull(12, 11, rounds={1: manifest(baseline=source)})
                self.assertEqual([a for a in self.reconcile() if a["kind"] == "fix"],
                                 [{"kind": "fix", "pr": 12, "sha": SHA, "code": "bad_baseline"}])
        self.assertFalse(any("factory-design-round:v1" in c["body"] for c in self.hub.comments[10]))
        with self.assertRaises(d.Invalid) as error:
            d.manifest(json.dumps({k: v for k, v in json.loads(manifest()).items() if k != "baseline"}), 1, FOLDER, set())
        self.assertEqual(str(error.exception), "bad_keys")
        present = {f"{FOLDER}/v{i}-{m}.png" for i in (1, 2, 3) for m in ("light", "dark")}
        for pick in (4, 0, "1", None):  # The designer recommends one variant of this round.
            with self.subTest(pick=pick), self.assertRaises(d.Invalid) as error:
                d.manifest(manifest().replace('"variant": 1', f'"variant": {json.dumps(pick)}'), 1, FOLDER, present)
            self.assertEqual(str(error.exception), "bad_recommend")

    def test_round_waits_for_the_session_and_a_bad_manifest_asks_for_one_fix_per_head(self):
        self.started()
        self.hub.pull(12, 11, rounds={1: manifest()})
        self.hub.timelines[12] = self.hub.timelines[12][:1]  # Still working.
        self.assertEqual(self.reconcile(), [])
        self.assertFalse(any("factory-design-round" in c["body"] for c in self.hub.comments[10]))
        self.hub.pull(12, 11, rounds={1: manifest().replace("First round.", "See @someone")})
        self.assertEqual(self.reconcile(), [{"kind": "fix", "pr": 12, "sha": SHA, "code": "bad_text"}])
        self.hub.comment(12, f"@copilot fix\n\n<!-- factory-design-fix:v1:12:{SHA} -->")
        self.assertEqual(self.reconcile(), [])
        for text, code in ((manifest().replace('"v2-dark.png"', '"v3-dark.png"'), "missing_image"),
                           (manifest(k=2), "bad_round"), ("{", "bad_json"),
                           (manifest().replace('"v1-light.png"', '"../x.png"'), "bad_images"),
                           (manifest().replace('"v1-light.png"', '{}'), "bad_images")):
            with self.subTest(code=code):
                with self.assertRaises(d.Invalid) as error:
                    d.manifest(text, 1, FOLDER, {f"{FOLDER}/v{i}-{m}.png" for i in (1, 2) for m in ("light", "dark")})
                self.assertEqual(str(error.exception), code)

    def test_owner_feedback_relays_and_others_are_ignored(self):
        self.posted()
        self.hub.comment(10, "Nice, but can you try a blue gradient?", user=OTHER)
        first = self.hub.comment(10, "I like variant 2, make three more with a blue gradient")
        second = self.hub.comment(10, "go with 2 but warmer")  # Not an approval: feedback.
        self.assertEqual(self.reconcile(), [{"kind": "feedback", "pr": 12, "idea": 10, "round": 1,
                                             "comments": [first["id"], second["id"]]}])
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-feedback:v1:10:{second['id']} -->", user=OWNER)
        self.assertEqual(self.reconcile(), [])

    def test_only_an_exact_owner_approval_finishes_and_names_the_variant(self):
        self.posted()
        self.hub.comment(10, "approved", user=OTHER)
        vague = self.hub.comment(10, "approved")  # Two variants: which one?
        self.assertEqual(self.reconcile(), [])
        self.assertTrue(self.hub.comments[10][-1]["body"].endswith(f"<!-- factory-design-note:v1:{vague['id']} -->"))
        self.assertNotIn(d.APPROVED, self.hub.labels(10))
        exact = self.hub.comment(10, "Approved 2.")
        self.assertEqual(self.reconcile(), [{"kind": "final", "pr": 12, "idea": 10, "round": 1, "variant": 2,
                                             "source": f"c{exact['id']}"}])
        self.assertEqual(self.hub.labels(10), {d.APPROVED})
        self.assertTrue(self.hub.comments[10][-1]["body"].endswith(
            f"<!-- factory-design-approved:v1:10:1:2:c{exact['id']} -->"))
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-final:v1:10:1:2:c{exact['id']} -->", user=OWNER)
        self.hub.comment(10, "Actually, one more round please")
        self.assertEqual(self.reconcile(), [])  # Approved: rounds end until the owner removes design:approved.

    def test_approved_mockups_are_the_approved_variants_images_on_main(self):
        # The planner must map each to a PR screenshot (coordinator 2026-12-21: #541 drifted from #528's mockups).
        self.posted()
        self.assertEqual(d.approved_mockups(REPO, 10), [])
        self.assertEqual(d.mockups_text(REPO, 10, False), "No approved design: omit `design_shots`.")
        self.hub.comment(10, "approved 2")
        self.reconcile()
        self.assertEqual(d.approved_mockups(REPO, 10), ["docs/design/mockups/next-feed/v2-dark.png",
                                                        "docs/design/mockups/next-feed/v2-light.png"])
        self.assertIn("- `docs/design/mockups/next-feed/v2-dark.png`", d.mockups_text(REPO, 10, True))

    def test_an_approval_posted_from_his_chat_counts_and_no_other_extra_text_does(self):
        self.assertEqual(d.approve_text("approved 2 (from chat)"), (True, 2))
        for body in ("approved 2 (from chat) but darker", "approved 2 (via chat)", "approved 2 (from chat) (from chat)",
                     "approved 2 - from chat", "make it blue (from chat)"):
            self.assertEqual(d.approve_text(body), (False, None), body)
        self.posted()
        self.hub.comment(10, "approved 2 (from chat)", user=OTHER)
        self.assertEqual(self.reconcile(), [])  # The suffix gives nobody else his say.
        self.hub.comment(10, "approved 2 (from chat)")
        self.assertEqual([a["kind"] for a in self.reconcile()], ["final"])

    def test_judge_pick_inside_a_copied_fence_counts(self):
        # #656 run 51669741012: the judge copied the prompt's fence; its pick (2) was deleted and variant 1 was built.
        text = f"Factory design pick (v1) {SHA}\n\nPick: 2\n\nOwner: no\n\nWhy: Bands stay for controls."
        for body, good in ((f"```text\n{text}\n```\n\n> Generated by x", True), (f"```\n{text}\n```", True), (text, True),
                           (f"Here it is:\n```text\n{text}\n```", False)):
            found = d.pick(self.hub.comment(12, body, user=BOT), SHA)
            self.assertEqual(found and found[1:], (2, "no", "Bands stay for controls.") if good else None, body)

    def test_an_approval_waits_for_the_round_his_later_request_asked_for(self):
        self.posted()  # #572: request 7968520231 was relayed, then `approved` 7968647949 finalized round 1 without it.
        ask = self.hub.comment(10, "Custom values")
        self.hub.comment(10, "approved 2")
        self.assertEqual([a["kind"] for a in self.reconcile()], ["feedback"])  # Same batch: relayed, no receipt.
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-feedback:v1:10:{ask['id']} -->", user=OWNER)
        self.hub.issues[10]["labels"].append({"name": d.APPROVED})
        self.hub.timelines[10] = [{"id": 77, "event": "labeled", "label": {"name": d.APPROVED}, "actor": OWNER, "created_at": "2026-12-21T11:00:00Z"}]
        self.assertEqual(self.reconcile() + self.reconcile(), [])  # Relayed: waits; the label comes off.
        self.hub.stamp += 31 * 60
        self.assertEqual(self.reconcile() + self.reconcile(), [])
        self.assertEqual(self.hub.labels(10), {d.ITERATING, d.ASK})

    def test_owner_label_approves_a_single_variant_round(self):
        found = self.posted(variants=1, k=2)  # Later rounds may refine one variant.
        self.hub.issues[10]["labels"].append({"name": d.APPROVED})
        self.hub.timelines[10] = [{"id": 77, "event": "labeled", "label": {"name": d.APPROVED}, "actor": BOT,
                                   "created_at": "2026-12-21T11:00:00Z"}]
        self.assertEqual(self.reconcile(), [])  # A bot's label is never an approval.
        self.hub.timelines[10][0]["actor"] = OWNER
        self.assertGreater(self.hub.timelines[10][0]["created_at"], found["created_at"])
        self.assertEqual(self.reconcile(), [{"kind": "final", "pr": 12, "idea": 10, "round": 2, "variant": 1,
                                             "source": "l77"}])

    def pick(self, variant=2, owner="no", why="Variant 2 keeps the flat bands and the centered timer.", sha=SHA):
        footer = "\n\n> Generated by Factory review\n\n<!-- gh-aw-agentic-workflow: Factory review -->\n"
        return self.hub.comment(12, f"Factory design pick (v1) {sha}\n\nPick: {variant}\n\nOwner: {owner}\n\n"
                                    f"Why: {why}{footer}", user=BOT)

    def test_factory_pick_finalizes_quietly_and_the_owner_can_override_it(self):
        self.posted()
        mine = self.pick()
        self.assertEqual(self.reconcile(), [{"kind": "final", "pr": 12, "idea": 10, "round": 1, "variant": 2,
                                             "source": f"j{mine['id']}"}])
        self.assertEqual(self.hub.labels(10), {d.APPROVED})
        receipt = self.hub.comments[10][-1]["body"]
        self.assertTrue(receipt.startswith("Factory pick: round 1, variant 2. Variant 2 keeps the flat bands"))
        self.assertNotIn("@", receipt)
        self.assertTrue(receipt.endswith(f"<!-- factory-design-approved:v1:10:1:2:j{mine['id']} -->"))
        self.assertEqual(d.approval(self.hub.comments[10], 10), (1, 2, f"j{mine['id']}"))
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-final:v1:10:1:2:j{mine['id']} -->", user=OWNER)
        self.assertEqual(self.reconcile(), [])
        self.hub.comment(10, "approved 2")  # Agrees with the pick: nothing new.
        self.assertEqual(self.reconcile(), [])
        override = self.hub.comment(10, "Make the timer bigger")  # The owner wins while the PR is open.
        self.assertEqual(self.reconcile(), [{"kind": "feedback", "pr": 12, "idea": 10, "round": 1,
                                             "comments": [override["id"]]}])
        self.assertEqual(self.hub.labels(10), {d.ITERATING})
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-feedback:v1:10:{override['id']} -->", user=OWNER)
        self.assertEqual(self.reconcile(), [])  # Round 1 already picked: the judge waits for round 2.
        self.hub.add_round(12, 2, manifest(k=2, variants=1), sha="d" * 40)
        self.hub.pulls[12]["head"]["sha"] = "d" * 40
        self.reconcile()
        self.assertTrue(any(c["body"] == d.JUDGE.format("d" * 40) for c in self.hub.comments[12]))
        exact = self.hub.comment(10, "approved")  # Round 2 answered his request (#596, #569): it counts.
        self.assertEqual(self.reconcile()[0]["source"], f"c{exact['id']}")

    def test_owner_pick_over_a_factory_pick_gets_its_own_finalize_request(self):
        self.posted()
        mine = self.pick()
        self.reconcile()
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-final:v1:10:1:2:j{mine['id']} -->", user=OWNER)
        exact = self.hub.comment(10, "approved 3")
        self.assertEqual(self.reconcile(), [{"kind": "final", "pr": 12, "idea": 10, "round": 1, "variant": 3,
                                             "source": f"c{exact['id']}"}])
        self.assertEqual(d.approval(self.hub.comments[10], 10), (1, 3, f"c{exact['id']}"))

        def read(path, pages=False):
            return self.hub.api(path)

        self.hub.files[12].append({"filename": "docs/design/next-feed-addendum.md", "status": "added"})
        self.assertEqual(d.gate(read, self.hub.pulls[12]), "design_open")  # The factory pick's finalize is stale.
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-final:v1:10:1:3:c{exact['id']} -->", user=OWNER)
        self.assertIsNone(d.gate(read, self.hub.pulls[12]))

    def test_owner_only_calls_ask_the_owner_once(self):
        for case in ("new direction", "reversal"):
            with self.subTest(case=case):
                self.setUp()
                self.posted()
                self.pick(owner=case, why="The idea asks for a darker palette than the flat bands")
                self.assertEqual(self.reconcile(), [])
                ask = self.hub.comments[10][-1]["body"]
                self.assertTrue(ask.startswith("Design round 1 needs your pick: "))  # No @ (owner 2026-12-23).
                self.assertTrue(ask.endswith(d.OWNER_ASK.format(10, 1)))
                if case == "new direction":
                    self.assertIn("it sets a new visual direction. The idea asks for a darker palette", ask)
                self.assertEqual(self.hub.labels(10), {d.ITERATING, d.ASK})
                self.reconcile()
                self.assertEqual(sum(d.OWNER_ASK.format(10, 1) in c["body"] for c in self.hub.comments[10]), 1)
                exact = self.hub.comment(10, "approved 3")
                self.assertEqual(self.reconcile()[0]["source"], f"c{exact['id']}")
                self.assertEqual(self.hub.labels(10), {d.APPROVED})  # Answered: needs:decision goes.

    def asks(self, k=1):
        return [c["body"] for c in self.hub.comments[10] if d.OWNER_ASK.format(10, k) in c["body"]]

    def test_owner_label_makes_every_round_his_question_and_never_runs_the_judge(self):
        # Owner 2026-12-29, from chat: "let me decide on the designs, don't decide for me".
        self.started()
        self.hub.issue(10, d.ITERATING, d.OWNER)
        self.hub.pull(12, 11, rounds={1: manifest()})
        self.assertEqual(self.reconcile(), [])
        [ask] = self.asks()
        self.assertIn("Design round 1 needs your pick. What changed: First round.", ask)
        self.assertIn("| 1. Variant 1 | 2. Variant 2 | 3. Variant 3 |\n| --- | --- | --- |\n| <img ", ask)
        self.assertRegex(ask, r"\| <img [^|]*v2-light\.png[^|]*><br><img [^|]*v2-dark\.png[^|]*> \|")
        self.assertIn("\n\nDesigner recommends variant 1: Variant 1 keeps the flat bands.\n", ask)
        self.assertIn("The factory picks nothing here. To choose, reply `approved 2` with its number; to ask", ask)
        self.assertNotIn("@", ask)
        self.assertEqual(self.hub.labels(10), {d.ITERATING, d.OWNER, d.ASK})
        self.pick()  # Not even a stray pick, a failed judge or a long wait decides for him.
        self.hub.comment(12, d.JUDGE_FAILED.format(SHA), user=BOT)
        self.hub.stamp += 48 * 3600
        self.hub.issue(10, d.ITERATING, d.OWNER)  # The label write was lost: the open question gets it back.
        self.assertEqual(self.reconcile(), [])
        self.assertEqual(self.hub.labels(10), {d.ITERATING, d.OWNER, d.ASK})
        change = self.hub.comment(10, "Make the timer bigger")
        self.assertEqual(self.reconcile()[0]["comments"], [change["id"]])
        self.assertEqual(self.hub.labels(10), {d.ITERATING, d.OWNER})
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-feedback:v1:10:{change['id']} -->", user=OWNER)
        self.assertEqual(self.reconcile(), [])
        self.assertEqual(self.hub.labels(10), {d.ITERATING, d.OWNER})  # Drawing: nothing waits for him.
        self.hub.add_round(12, 2, manifest(k=2, variants=2), sha="d" * 40)
        self.hub.pulls[12]["head"]["sha"] = "d" * 40
        self.assertEqual(self.reconcile(), [])
        self.assertEqual((len(self.asks()), len(self.asks(2))), (1, 1))
        self.assertIn(d.ASK, self.hub.labels(10))
        self.assertIsNone(d.approval(self.hub.comments[10], 10))
        self.assertFalse(any(p == d.REVIEW + "/dispatches" for _, p, _ in self.hub.writes))
        exact = self.hub.comment(10, "approved 2")
        self.assertEqual(self.reconcile(), [{"kind": "final", "pr": 12, "idea": 10, "round": 2, "variant": 2,
                                             "source": f"c{exact['id']}"}])
        self.assertEqual(self.hub.labels(10), {d.APPROVED, d.OWNER})
        self.assertEqual(self.reconcile()[0]["kind"], "final")  # Settled: only the unsent finalize request repeats.
        self.assertEqual(self.hub.labels(10), {d.APPROVED, d.OWNER})

    def test_owner_label_set_late_undoes_a_factory_pick_until_he_answers(self):
        for source in "jd":
            for answer, picked in (("approved 2", 2), ("approved 3", 3)):
                with self.subTest(source=source, answer=answer):
                    self.setUp()
                    round_comment = self.posted()
                    row = self.pick() if source == "j" else self.hub.comment(12, d.JUDGE_FAILED.format(SHA), user=BOT)
                    [final] = self.reconcile()
                    row = row if source == "j" else round_comment
                    self.assertEqual(final["source"], f"{source}{row['id']}")
                    mark = f"<!-- factory-design-final:v1:10:1:{final['variant']}:{final['source']} -->"
                    self.hub.comment(12, mark, user=OWNER)
                    self.hub.files[12] = [{"filename": "docs/design/next-feed-addendum.md", "status": "added"}]  # Finalized.

                    def read(path, pages=False):
                        return self.hub.api(path)

                    self.assertIsNone(d.gate(read, self.hub.pulls[12]))
                    self.hub.issues[10]["labels"].append({"name": d.OWNER})
                    self.assertEqual(d.gate(read, self.hub.pulls[12]), "design_open")  # Before the design job runs.
                    self.assertEqual(self.reconcile(), [])
                    self.assertEqual(self.reconcile(), [])
                    [ask] = self.asks()
                    self.assertIn("v3-dark.png", ask)
                    self.assertNotIn("factory-design-round", ask)
                    self.assertEqual(self.hub.labels(10), {d.ITERATING, d.OWNER, d.ASK})
                    exact = self.hub.comment(10, answer)
                    [final] = self.reconcile()
                    self.assertEqual((final["variant"], final["source"]), (picked, f"c{exact['id']}"))
                    self.assertEqual(self.hub.labels(10), {d.APPROVED, d.OWNER})
                    self.assertEqual(d.gate(read, self.hub.pulls[12]), "design_open")
                    self.hub.comment(12, f"<!-- factory-design-final:v1:10:1:{picked}:c{exact['id']} -->", user=OWNER)
                    self.assertIsNone(d.gate(read, self.hub.pulls[12]))

    def test_owner_label_set_late_ignores_his_approval_of_an_earlier_round(self):
        self.posted()
        self.hub.timelines[10] = [{"id": 77, "event": "labeled", "actor": OWNER, "created_at": self.hub.now(),
                                   "label": {"name": d.APPROVED}}]
        change = self.hub.comment(10, "Make the timer bigger")
        self.reconcile()
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-feedback:v1:10:{change['id']} -->", user=OWNER)
        self.hub.add_round(12, 2, manifest(k=2), sha="d" * 40)
        self.hub.pulls[12]["head"]["sha"] = "d" * 40
        self.reconcile()
        self.pick(sha="d" * 40)
        self.assertEqual(self.reconcile()[0]["round"], 2)
        self.hub.issues[10]["labels"].append({"name": d.OWNER})
        self.assertEqual(self.reconcile(), [])
        self.assertEqual(len(self.asks(2)), 1)
        self.assertEqual(self.hub.labels(10), {d.ITERATING, d.OWNER, d.ASK})

    def test_owner_label_set_late_keeps_his_own_approval(self):
        for how in ("comment", "label"):
            with self.subTest(how=how):
                self.setUp()
                self.posted()
                self.pick()
                self.reconcile()
                if how == "comment":  # He had agreed with the factory's pick, which left no receipt of his own.
                    source = f"c{self.hub.comment(10, 'approved 2')['id']}"
                    self.assertNotEqual(self.reconcile()[0]["source"], source)
                    self.hub.issues[10]["labels"].append({"name": d.OWNER})
                else:
                    self.hub.issues[10]["labels"].append({"name": d.OWNER})
                    self.hub.timelines[10] = [{"id": 77, "event": "labeled", "actor": OWNER, "created_at": self.hub.now(),
                                               "label": {"name": d.APPROVED}}]
                    self.assertEqual(self.reconcile(), [])  # Three variants: the label alone names none.
                    self.assertIn("Which variant should I keep?", self.hub.comments[10][-1]["body"])
                    source = f"c{self.hub.comment(10, 'approved 2')['id']}"
                [final] = self.reconcile()
                self.assertEqual((final["variant"], final["source"]), (2, source))

    def test_failed_judge_takes_the_designers_recommendation(self):
        # Coordinator 2026-12-24: a failed pick isn't a question for the owner.
        for case in ("variant 4", "failed", "timeout"):
            with self.subTest(case=case):
                self.setUp()
                round_comment = self.posted()
                if case == "variant 4":
                    self.pick(variant=4)
                elif case == "failed":
                    self.hub.comment(12, d.JUDGE_FAILED.format(SHA), user=OWNER)  # Pasted by a person: no.
                    self.assertEqual(self.reconcile(), [])
                    self.hub.comment(12, d.JUDGE_FAILED.format(SHA), user=BOT)
                else:
                    self.assertEqual(self.reconcile(), [])  # Still inside JUDGE_WAIT.
                    self.hub.stamp += 31 * 60
                self.assertEqual(self.reconcile(), [{"kind": "final", "pr": 12, "idea": 10, "round": 1, "variant": 1,
                                                     "source": f"d{round_comment['id']}"}])
                self.assertEqual(sum(c["body"] == d.JUDGE.format(SHA) for c in self.hub.comments[12]), 1)
                receipt = self.hub.comments[10][-1]["body"]
                self.assertIn("The judge gave no usable pick, so this is the designer's recommendation: "
                              "Variant 1 keeps the flat bands.", receipt)
                self.assertNotIn(d.OWNER_ASK.format(10, 1), "".join(c["body"] for c in self.hub.comments[10]))
                self.assertEqual(self.hub.labels(10), {d.APPROVED})
                self.assertEqual(d.approval(self.hub.comments[10], 10), (1, 1, f"d{round_comment['id']}"))

    def test_owner_reply_undoes_a_designer_recommendation(self):
        self.posted()
        self.hub.comment(12, d.JUDGE_FAILED.format(SHA), user=BOT)
        late = []
        finish = d.finish
        def racing(*args, **kwargs):  # He replies after the judge read the idea, before the receipt.
            late.append(self.hub.comment(10, "Make the timer bigger"))
            return finish(*args, **kwargs)
        with patch.object(d, "finish", racing):
            self.assertEqual(self.reconcile()[0]["kind"], "final")
        self.assertEqual(self.reconcile(), [{"kind": "feedback", "pr": 12, "idea": 10, "round": 1,
                                             "comments": [late[0]["id"]]}])
        self.assertEqual(self.hub.labels(10), {d.ITERATING})

    def test_failed_judge_waits_for_a_newer_round_in_the_pr(self):
        self.posted()
        self.hub.timelines[12] = self.hub.timelines[12][:1]  # Round 2 pushed; the session is still working.
        self.hub.add_round(12, 2, manifest(k=2, variants=1), sha="d" * 40)
        self.hub.comment(12, d.JUDGE_FAILED.format(SHA), user=BOT)
        self.assertEqual(self.reconcile(), [])  # No receipt, no ask, no fetch of round 2 at round 1's head.
        self.assertEqual(self.hub.labels(10), {d.ITERATING})
        self.assertFalse(any("needs your pick" in c["body"] for c in self.hub.comments[10]))

    def test_no_judge_or_pick_while_a_newer_round_is_in_the_pr(self):
        self.posted()
        self.hub.comments[12] = [c for c in self.hub.comments[12] if c["body"] != d.JUDGE.format(SHA)]
        self.hub.timelines[12] = self.hub.timelines[12][:1]  # Round 2 pushed; the session is still working.
        self.hub.add_round(12, 2, manifest(k=2, variants=1), sha="d" * 40)
        self.pick()  # Usable pick of round 1.
        self.assertEqual(self.reconcile(), [])
        self.assertIsNone(d.approval(self.hub.comments[10], 10))
        self.assertFalse(any("needs your pick" in c["body"] for c in self.hub.comments[10]))
        self.assertFalse(any(c["body"] == d.JUDGE.format(SHA) for c in self.hub.comments[12]))

    def test_judge_sees_one_round_sheet(self):
        # Run 51500100190: six 920x2000 PNGs, five dropped as oversized; the judge saw one.
        self.posted()
        sheets = []
        with tempfile.TemporaryDirectory() as out, \
                patch.object(d, "png", lambda repo, path, sha: path.encode()), \
                patch.object(d, "sheet", lambda variants, images, folder, root: sheets.append((variants, images))):
            text = d.judge_context(REPO, 12, SHA, Path(out), "/tmp/gh-aw/fidelity", Path(__file__).resolve().parents[1])
        [(variants, images)] = sheets
        self.assertEqual([title for title, _ in variants], ["Variant 1", "Variant 2", "Variant 3"])
        self.assertEqual(len(images), 6)
        self.assertEqual(text.count("/tmp/gh-aw/fidelity/"), 1)
        self.assertIn("open `/tmp/gh-aw/fidelity/round.png`", text)

    def test_only_a_wellformed_pick_on_this_head_counts(self):
        self.posted()
        good = self.pick()
        self.assertEqual(d.pick(good, SHA)[1:], (2, "no", "Variant 2 keeps the flat bands and the centered timer."))
        self.assertIsNone(d.pick(good, "d" * 40))
        self.assertIsNone(d.pick(good | {"user": OWNER}, SHA))
        self.assertIsNone(d.pick(self.pick(why="Ask @someone"), SHA))
        self.assertIsNone(d.pick(self.pick(why="See https://example.com"), SHA))
        self.assertEqual(d.pick(self.pick(why="Keeps `surfaceRecessed` bands"), SHA)[3], "Keeps surfaceRecessed bands.")
        bad = self.hub.comment(12, f"Factory design pick (v1) {SHA}\n\nPick: two", user=BOT)
        self.assertEqual(d.verify_pick(REPO, 12, SHA, str(good["id"])), 0)
        with redirect_stdout(StringIO()), patch("sys.stderr", StringIO()):
            self.assertEqual(d.verify_pick(REPO, 12, SHA, str(bad["id"])), 1)
            self.assertEqual(d.verify_pick(REPO, 12, SHA, ""), 1)
        self.assertIn(("DELETE", f"issues/comments/{bad['id']}", None), self.hub.writes)
        self.assertEqual(sum(c["body"] == d.JUDGE_FAILED.format(SHA) for c in self.hub.comments[12]), 2)
        self.hub.comment(10, "unrelated", user=BOT)
        with self.assertRaises(ValueError):
            d.verify_pick(REPO, 12, SHA, str(self.hub.comments[10][-1]["id"]))

    def test_admission_holds_the_design_pr_until_the_owner_finalize_request(self):
        self.posted()
        pull = self.hub.pulls[12]
        self.hub.files[12].append({"filename": "docs/design/next-feed-addendum.md", "status": "added"})

        def read(path, pages=False):
            return self.hub.api(path)

        self.assertEqual(d.gate(read, pull), "design_open")
        self.assertEqual(d.gate(read, pull | {"body": "Fixes #10"}), "design_scope")  # Must close the task, not the idea.
        exact = self.hub.comment(10, "approved 1")
        self.reconcile()
        self.assertEqual(d.gate(read, pull), "design_open")  # Approved, finalize not yet requested.
        self.hub.comment(12, f"@copilot ...\n\n<!-- factory-design-final:v1:10:1:1:c{exact['id']} -->", user=OWNER)
        self.assertIsNone(d.gate(read, pull))
        self.hub.files[12].append({"filename": "App/TodayView.swift", "status": "modified"})
        self.assertEqual(d.gate(read, pull), "design_scope")
        self.hub.files[12].pop()
        self.assertEqual(d.gate(read, pull | {"body": "Fixes #11\nFixes #10"}), "design_scope")
        self.assertEqual(d.gate(read, pull | {"body": "Docs only."}), "design_scope")  # Bound: body can't unbind.
        self.hub.pull(13, 99)  # Copilot PR with a round manifest, no task line, never bound: held.
        self.hub.files[13] = [{"filename": f"{FOLDER}/round.json", "status": "added"}]
        self.assertEqual(d.gate(read, self.hub.pulls[13] | {"body": "Docs only."}), "design_open")
        self.hub.files[13] = [{"filename": "docs/design/pebble-spec.md", "status": "modified"}]
        self.assertIsNone(d.gate(read, self.hub.pulls[13] | {"body": "Docs only."}))
        self.hub.issue(30)
        self.assertEqual(d.gate(read, pull | {"body": "Fixes #30"}), "design_scope")  # Bound PR can't retarget.
        self.assertIsNone(d.gate(read, self.hub.pulls[13] | {"body": "Fixes #30"}))  # Ordinary idea PR.
        mine = self.hub.pulls[13] | {"assignees": [OWNER], "head": {"sha": SHA, "ref": "docs/x", "repo": {"full_name": REPO}}}
        self.hub.files[13] = [{"filename": f"{FOLDER}/round.json", "status": "added"}]
        self.assertIsNone(d.gate(read, mine | {"body": "Docs only."}))  # Owner's own PR, no Copilot: not a design PR.

    def test_task_timeline_binds_a_design_pr_whose_body_dropped_the_task(self):
        # Review: before binding, a designer PR retargeted to an ordinary issue with an App change and no manifest
        # passed the gate. The task's timeline keeps the reference the PR made when it opened.
        self.started()
        self.hub.issue(30)
        self.hub.pull(12, 11)
        pull = self.hub.pulls[12] | {"body": "Fixes #30"}
        self.hub.pulls[12] = pull
        self.hub.files[12] = [{"filename": "App/TodayView.swift", "status": "modified"}]

        def read(path, pages=False):
            return self.hub.api(path)

        self.assertIsNone(d.gate(read, pull))  # Without provenance it looks ordinary...
        self.hub.timelines[11] = [{"event": "cross-referenced", "source": {"issue": {
            "number": 12, "pull_request": {}, "user": OWNER, "assignees": [OWNER, COPILOT],
            "repository": {"full_name": REPO}}}}]
        self.assertEqual(d.gate(read, pull), "design_open")  # ...the task timeline says otherwise.
        self.reconcile()
        self.assertEqual(d.binding(self.hub.comments[12]), (11, 10))
        self.assertEqual(d.gate(read, pull), "design_scope")  # Bound: must close its task, docs/design only.


class RoutingTests(unittest.TestCase):
    def test_planner_recovery_and_builder_skip_open_designs(self):
        for label in ("design:needed", "design:iterating"):
            with self.subTest(label=label):
                issue = {"number": 5, "state": "open", "assignees": [], "labels": [{"name": label}],
                         "user": {"login": "fixture-owner"}, "body": FORM}
                self.assertFalse(planner_recovery.eligible(issue, frozenset({"fixture-owner"})))
                self.assertIsNone(assignment.eligible(None, issue | {"labels": issue["labels"] + [{"name": "plan:posted"}]},
                                                      frozenset({"fixture-owner"})))
        planner = (WORKFLOWS / "factory-planner.md").read_text()
        self.assertIn('.name != "design:needed" and\n            .name != "design:iterating"', planner)
        self.assertIn('.name != "design:needed" and\n            .name != "design:iterating"',
                      (WORKFLOWS / "factory-planner.lock.yml").read_text())  # ci-core recompiles the lock from the .md.

    def test_recovery_never_publishes_a_plan_that_needs_design(self):
        plan = ("Factory plan (v1)\n- [ ] Architecture/simplicity: a\n- [ ] Design/accessibility: b\n"
                "- [ ] Security/privacy: c\n- [ ] Test: d\n```json\n" + json.dumps({
                    "architecture": "a", "design": "Mock the details sheet.", "security": "c", "test": "d", "risk": "low",
                    "decision_needed": False, "question": "", "options": [], "recommendation": "", "decision_class": "",
                    "needs_design": True}) + "\n```")
        stamp = "2026-12-21T10:00:00Z"
        comment = {"id": 42, "body": plan, "user": BOT, "created_at": stamp, "updated_at": stamp,
                   "issue_url": f"https://api.github.com/repos/{REPO}/issues/5"}
        issue = {"number": 5, "title": "Synthetic idea", "body": FORM, "labels": [], "user": OWNER}
        writes = []
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO):
            planner_recovery.resume(REPO, issue, [comment], comment, lambda *w: writes.append(w))
        self.assertEqual([w[:2] for w in writes], [(f"repos/{REPO}/issues/comments/42", "PATCH"),
                                                   (f"repos/{REPO}/issues/5/labels", "POST")])
        self.assertTrue(writes[0][2]["body"].endswith(planner_recovery.DESIGN_FIRST))
        writes.clear()
        mockup = "docs/design/mockups/feed-estimate/long-light.png"
        comment["body"] = comment["body"].replace('"needs_design": true', f'"needs_design": true, "design_shots": '
                                                  f'{{"{mockup}": "estimate-light-details-long"}}')
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO), \
             patch.object(d, "approved_mockups", return_value=[mockup]):  # Design merged: publish as usual.
            planner_recovery.resume(REPO, issue | {"labels": [{"name": "design:approved"}]}, [comment], comment,
                                    lambda *w: writes.append(w))
        self.assertIn({"labels": ["plan:posted"]}, [w[2] for w in writes])
        # Review: a plan published before `design_shots` on an approved idea failed every wake. Drop it, bounded retry.
        writes.clear()
        old = comment | {"body": comment["body"].replace(f', "design_shots": {{"{mockup}": "estimate-light-details-long"}}', "")}
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO), patch.object(d, "approved_mockups", return_value=[mockup]):
            planner_recovery.resume(REPO, issue | {"labels": [{"name": "design:approved"}]}, [old], old,
                                    lambda *w: writes.append(w))
        self.assertEqual([w[:2] for w in writes], [(f"repos/{REPO}/issues/comments/42", "DELETE"),
                                                   (f"repos/{REPO}/issues/5/comments", "POST"),
                                                   (f"repos/{REPO}/{planner_recovery.WORKFLOW}/dispatches", "POST")])
        self.assertEqual(writes[2][2]["inputs"]["reason"], "design_shots")

    def test_design_tasks_hold_no_build_back(self):
        task = {"number": 11, "state": "open", "user": BOT, "assignees": [{"id": 198982749}],
                "labels": [{"name": "factory:design"}]}
        pull = {"number": 12, "user": {"id": 198982749}, "head": {"repo": {"full_name": REPO}, "ref": "copilot/x"},
                "assignees": [], "labels": [], "body": "Fixes #11", "created_at": "t"}
        self.assertEqual(assignment.copilots([task], [pull], {}, REPO), set())
        forged = task | {"user": OWNER}  # Label alone frees nothing: only the controller's own task issue.
        self.assertEqual(assignment.copilots([forged], [pull], {}, REPO), {12})


class RelayTests(unittest.TestCase):
    """The checkout-free design-relay job: re-reads its inputs, then writes as the owner."""

    def setUp(self):
        self.script = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]["design-relay"]["steps"][0]["run"]
        self.hub = Hub()
        self.hub.issue(10, d.ITERATING)
        self.hub.issue(11, d.TASK, user=BOT, body=d.task_body(10))
        self.hub.pull(12, 11)
        self.hub.comment(12, "Designer PR.\n\n<!-- factory-design-pr:v1:11:10 -->", user=BOT)
        self.posts = []

    def gh(self, args, input=None, env=None, timeout=None):
        args = list(args[2:])
        write = env is not None and env.get("GH_TOKEN") == "pat"
        if args == ["user"]:
            return json.dumps({"type": "User", "login": "Fixture-Owner"}).encode()
        if args[:2] == ["--method", "POST"]:
            self.assertTrue(write)
            path, body = args[2].removeprefix(f"repos/{REPO}/"), json.loads(input)
            self.posts.append((path, body))
            if path.endswith("/assignees"):
                return json.dumps({"assignees": [{"id": 198982749}]}).encode()
            return b"{}"
        self.assertFalse(write)  # Reads use the workflow token.
        if args[:2] == ["--paginate", "--slurp"]:
            return json.dumps([self.hub.api(args[2])]).encode()
        path = args[0].removeprefix(f"repos/{REPO}/")
        if m := re.fullmatch(r"pulls/(\d+)", path):
            return json.dumps(self.hub.pulls[int(m[1])]).encode()
        if m := re.fullmatch(r"issues/comments/(\d+)", path):
            return json.dumps(next(c for rows in self.hub.comments.values() for c in rows if c["id"] == int(m[1]))).encode()
        return json.dumps(self.hub.api(args[0])).encode()

    def relay(self, actions):
        env = {"GITHUB_REPOSITORY": REPO, "OWNER": "fixture-owner", "GH_TOKEN": "workflow", "AGENT_TOKEN": "pat",
               "ACTIONS_JSON": json.dumps(actions)}
        with patch.dict(os.environ, env), patch("subprocess.check_output", side_effect=self.gh), \
             redirect_stdout(StringIO()) as out:
            try:
                exec(self.script, {"__name__": "relay"})
            except SystemExit as stop:
                return str(stop), out.getvalue()
        return None, out.getvalue()

    def test_assigns_the_designer_with_its_model_and_brief(self):
        self.hub.timelines[11] = []
        self.assertEqual(self.relay([{"kind": "assign", "issue": 11, "idea": 10, "model": "gpt-6.3-astra"}])[0], None)
        [(path, body)] = self.posts
        self.assertEqual(path, "issues/11/assignees")
        self.assertEqual(body["agent_assignment"]["model"], "gpt-6.3-astra")
        self.assertIn("Read #10", body["agent_assignment"]["custom_instructions"])
        self.assertIn("`Fixes #11`", body["agent_assignment"]["custom_instructions"])
        self.posts.clear()
        self.hub.issues[11]["body"] = d.task_body(99)  # Task for another idea: refused.
        self.assertIn("failed", self.relay([{"kind": "assign", "issue": 11, "idea": 10, "model": "gpt-6.3-astra"}])[0])
        self.assertEqual(self.posts, [])

    def test_feedback_quotes_only_verified_owner_comments_once(self):
        mine = self.hub.comment(10, "Make three more\nwith a blue gradient")
        action = {"kind": "feedback", "pr": 12, "idea": 10, "round": 1, "comments": [mine["id"]]}
        self.assertEqual(self.relay([action])[0], None)
        [(path, body)] = self.posts
        self.assertEqual(path, "issues/12/comments")
        self.assertTrue(body["body"].startswith("@copilot The owner replied to design round 1 on #10"))
        self.assertIn("> Make three more\n> with a blue gradient\n", body["body"])
        self.assertTrue(body["body"].endswith(f"<!-- factory-design-feedback:v1:10:{mine['id']} -->"))
        self.hub.comment(12, body["body"], user=OWNER)
        self.posts.clear()
        self.assertEqual(self.relay([action])[0], None)  # Marker present: no second post.
        theirs = self.hub.comment(10, "ship it", user=OTHER)
        self.assertIn("failed", self.relay([action | {"comments": [theirs["id"]]}])[0])
        self.assertEqual(self.posts, [])

    def test_finalize_needs_the_controller_receipt_and_the_approved_label(self):
        exact = self.hub.comment(10, "approved 2")
        action = {"kind": "final", "pr": 12, "idea": 10, "round": 1, "variant": 2, "source": f"c{exact['id']}"}
        self.assertIn("failed", self.relay([action])[0])
        self.hub.issues[10]["labels"] = [{"name": d.APPROVED}]
        self.hub.comment(10, f"Approved.\n\n<!-- factory-design-approved:v1:10:1:2:c{exact['id']} -->", user=BOT)
        self.assertEqual(self.relay([action])[0], None)
        [(_, body)] = self.posts
        self.assertIn("approved design round 1, variant 2", body["body"])
        self.assertIn("`Fixes #11` as the only closing line", body["body"])
        self.assertTrue(body["body"].endswith(f"<!-- factory-design-final:v1:10:1:2:c{exact['id']} -->"))

    def test_factory_pick_finalizes_only_with_the_bot_pick_on_this_pr(self):
        fake = self.hub.comment(12, f"Factory design pick (v1) {SHA}\n\nPick: 2", user=OWNER)
        real = self.hub.comment(12, f"Factory design pick (v1) {SHA}\n\nPick: 2", user=BOT)
        self.hub.issues[10]["labels"] = [{"name": d.APPROVED}]
        for c in (fake, real):
            self.hub.comment(10, f"Factory pick.\n\n<!-- factory-design-approved:v1:10:1:2:j{c['id']} -->", user=BOT)
        action = {"kind": "final", "pr": 12, "idea": 10, "round": 1, "variant": 2}
        self.assertIn("failed", self.relay([action | {"source": f"j{fake['id']}"}])[0])
        self.assertEqual(self.posts, [])
        self.assertEqual(self.relay([action | {"source": f"j{real['id']}"}])[0], None)
        [(_, body)] = self.posts
        self.assertTrue(body["body"].startswith("@copilot The factory judge picked design round 1, variant 2 on #10: "
                                                f"https://github.com/{REPO}/pull/12#issuecomment-{real['id']}."))


class RenderTests(unittest.TestCase):
    def test_pebble_css_matches_the_tokens(self):
        tokens = json.loads((ROOT / "docs/design/pebble-tokens.json").read_text())
        self.assertEqual((ROOT / "docs/design/mockups/pebble.css").read_text(), pebble_css.css(tokens))

    def test_no_font_binary_is_tracked(self):
        # Owner 2026-12-21: Apple's SF fonts are licensed for mockups only; never commit or redistribute them.
        for name, head, tail in (("a.ttf", b"", b""), ("SF.OTF", b"", b""), ("x.bin", b"OTTO", b""),
                                 ("x.woff2", b"", b""), ("SF-Pro.dmg", b"", b""), ("blob", b"xar!", b""),
                                 ("image", b"\x00\x00", b"koly")):
            with self.subTest(name=name):
                self.assertTrue(font_binary(name, head, tail))
        self.assertFalse(font_binary("mock.png", b"\x89PNG", b""))
        tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).decode().split("\0")
        found = []
        for name in filter(None, tracked):
            path = ROOT / name
            if not path.is_file():
                continue
            with open(path, "rb") as f:
                head = f.read(4)
                f.seek(max(path.stat().st_size - 512, 0))
                tail = f.read(4)
            if font_binary(name, head, tail):
                found.append(name)
        self.assertEqual(found, [], "Font binaries must not be committed (ADR 0020).")

    def test_baseline_takes_the_newest_green_main_run_with_all_its_screenshots(self):
        from scripts.design import baseline

        def artifact(n, run, branch="main", expired=False):
            return {"id": n, "expired": expired, "workflow_run": {"id": run, "head_branch": branch}}
        lists = {"quick-log-screenshots": [artifact(1, 905, "feat/x"), artifact(2, 904), artifact(3, 903), artifact(4, 902)],
                 "quick-log-screenshots-screens": [artifact(5, 904), artifact(7, 902),
                                                   artifact(8, 905, "feat/x")]}
        runs = {904: "failure", 903: "success", 902: "success"}  # 903: one Mac, one artifact (ADR 0025).

        def gh(path, raw=False):
            if m := re.fullmatch(r"repos/x/y/actions/artifacts\?name=([a-z-]+)&per_page=50", path):
                return {"artifacts": lists[m[1]]}
            run = int(path.rsplit("/", 1)[1])
            return {"id": run, "conclusion": runs[run], "head_branch": "main", "path": ".github/workflows/ci.yml",
                    "head_sha": "e" * 40, "created_at": "t"}

        with patch.object(baseline, "gh", side_effect=gh):
            run, ids = baseline.newest("x/y")
            self.assertEqual((run["id"], ids), (903, {"quick-log-screenshots": 3}))
            runs[903] = "failure"
            run, ids = baseline.newest("x/y")
            self.assertEqual((run["id"], ids), (902, {"quick-log-screenshots": 4, "quick-log-screenshots-screens": 7}))
            lists["quick-log-screenshots"][-1]["expired"] = True
            self.assertEqual(baseline.newest("x/y"), (None, None))
        self.assertIn("/docs/design/mockups/baseline/", subprocess.run(
            ["git", "check-ignore", "-v", "docs/design/mockups/baseline/SOURCE.json"], cwd=ROOT,
            capture_output=True, text=True).stdout)

    def test_renderer_refuses_a_missing_real_app_screenshot(self):
        from scripts.design import render
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            page = Path(folder) / "x.html"
            page.write_text('<div class="phone" style="--real: url(baseline/no-such-screen.png)"></div>')
            with self.assertRaises(SystemExit) as stop:
                render.render(page, (402, 874), "chrome-not-needed", True)
        self.assertIn("no-such-screen.png", str(stop.exception))

    def test_renderer_refuses_network_loads_and_stamps_the_fallback(self):
        from scripts.design import render
        self.assertTrue(render.REMOTE.search('<link href="https://fonts.example/x.css">'))
        self.assertTrue(render.REMOTE.search("background: url(//cdn.example/x.png)"))
        self.assertFalse(render.REMOTE.search('<link rel="stylesheet" href="../../pebble.css">'))
        self.assertIn("fallback font</div></body>", render.page("<body></body>", real=False))
        with patch.object(render.sys, "platform", "linux"):
            self.assertEqual(render.page("<body></body>", real=True), "<body></body>")


if __name__ == "__main__":
    unittest.main()
