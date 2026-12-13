from contextlib import redirect_stdout
import io
import json
import os
import unittest
from unittest.mock import mock_open, patch
from urllib.parse import parse_qs, urlsplit

from scripts.factory import tick


REPO = "example/synthetic"
START = "2026-01-02T00:00:00Z"
PLAN_TIME = "2026-01-03T00:00:00Z"
DONE = "2026-01-03T01:00:00Z"
NOW = "2026-01-03T02:00:00Z"
BOT = {"id": tick.BOT_ID, "login": "github-actions[bot]"}
HUMAN = {"id": 8, "login": "owner"}
AGENT = {"id": tick.COPILOT_ID, "login": "copilot-swe-agent[bot]"}


def issue(n, labels=(), assignees=(), **overrides):
    return {"number": n, "state": "open", "created_at": START, "updated_at": NOW, "labels": [
        {"name": name} for name in labels], "assignees": list(assignees), "body": "", "title": "", "user": HUMAN} | overrides


def pull(n, **overrides):
    return issue(n, head={"ref": "copilot/test", "repo": {"full_name": REPO}, "sha": "a" * 40},
                 base={"ref": "main"}, user=AGENT) | overrides


def labeled(name, stamp=PLAN_TIME, event="labeled"):
    return {"event": event, "label": {"name": name}, "created_at": stamp}


class Fixture:
    now = tick.parse_time(NOW)
    repo = REPO
    remaining = 4210

    def __init__(self):
        self.report = issue(99, body=f"{tick.REPORT_MARKER}\n{tick.STATE_MARKER}{{}} -->\nKeep watchdog state",
                            user=BOT)
        self.rows = {("issues", "open"): [self.report]}
        self.writes = []
        self.status_writes = []
        self.pinned = False
        self.editor = None
        self.links = []
        self.closed = {}

    def pages(self, path, **params):
        return iter(self.rows.get((path, params.get("state")), []))

    def call(self, path, method="GET", body=None):
        if path == "graphql":
            if "isPinned" in body["query"]:
                if "mutation" in body["query"]:
                    self.pinned = True
                    return {"data": {"pinIssue": {"issue": {"id": "test", "isPinned": True}}}}
                return {"data": {"repository": {"issue": {
                    "id": "test", "isPinned": self.pinned, "body": self.status["body"], "title": self.status["title"],
                    "state": self.status["state"].upper(), "author": {"__typename": "Bot", "databaseId": tick.BOT_ID},
                    "lastEditedAt": NOW if self.editor else None, "editor": self.editor, "renames": {"nodes": []}}}}}
            return {"data": {"repository": {"issue": {"closedByPullRequestsReferences": {
                "nodes": self.links, "pageInfo": {"hasNextPage": False}}}}}}
        if method == "GET":
            return self.closed[path]
        if body.get("title") == tick.status.TITLE or path == "issues/100":
            self.status_writes.append((path, method, body["body"]))
            if method == "POST":
                self.status = issue(100, user=BOT, **body)
                self.rows["issues", "open"].append(self.status)
            else:
                self.status.update(body)
            return self.status
        self.writes.append((path, method, body["body"]))
        if path == "issues":
            report = issue(99, user=BOT, **body)
            self.rows["issues", "open"].append(report)
            return report
        self.rows["issues/99/comments", None] = [dict(id=81, user=BOT, updated_at=NOW, **body)]


class TickTests(unittest.TestCase):
    def test_major_launch_failure_status_is_bound_to_owner_and_head(self):
        api = Fixture()
        sha = "a" * 40
        head = {"ref": "dependabot/pkg", "repo": {"full_name": REPO}, "sha": sha}
        api.rows["pulls", "open"] = [pull(5, head=head, labels=[{"name": "factory:major-pending"}],
                                         user={"id": tick.DEPENDABOT_ID, "login": "dependabot[bot]"})]
        report = {"event": "commented", "issue_url": f"https://api.github.com/repos/{REPO}/issues/5",
                  "user": HUMAN | {"type": "User"}, "created_at": DONE, "updated_at": DONE,
                  "body": f"Dependabot review not started for head `{sha}` after two launch attempts."
                          f"\n\n<!-- factory-dependabot-not-started:v1:{sha} -->"}
        timeline = api.rows["issues/5/timeline", None] = [
            report | {"user": AGENT}, report | {"updated_at": NOW},
        ]
        with patch.dict(os.environ, {"FACTORY_OWNER_LOGIN": "owner"}):
            tick.reconcile(api, ["owner"], {})
            self.assertNotIn("Dependabot review not started", api.status["body"])
            timeline.append(report)
            tick.reconcile(api, ["owner"], {})
            row = next(r for r in tick.status.parse(api.status["body"], REPO)["rows"] if r["number"] == 5)
            self.assertEqual((row["head"], row["reason"]), (sha, "Dependabot review not started"))
            api.rows["pulls", "open"][0]["head"] = head | {"sha": "b" * 40}
            tick.reconcile(api, ["owner"], {})
            self.assertNotIn("Dependabot review not started", api.status["body"])

    def test_pinned_status_edits_only_changed_rows_and_preserves_last_success_on_failure(self):
        api = Fixture()
        api.rows["issues", "open"].extend((issue(3, ["plan:posted"], title="private title"),
                                           issue(4, ["factory:parked"], body="private reason"),
                                           issue(5, title=tick.status.TITLE, body=tick.status.MARKER)))
        api.rows["issues/3/events", None] = [labeled("plan:posted")]
        api.rows["pulls", "open"] = [pull(6, draft=True), pull(7, base={"ref": "release"})]
        sweeps = {"assign": {"result": "success", "outputs": {"reasons": "3:assign_cap 4:private_text"}},
                  "watchdog": {"result": "success", "outputs": {"retries": "6:repair:1"}}}
        with patch.dict(os.environ, {"FACTORY_MAX_IN_FLIGHT": "1", "GITHUB_RUN_ID": "73"}):
            tick.reconcile(api, ["owner"], sweeps)
            tick.reconcile(api, ["owner"], sweeps)
            self.assertTrue(api.pinned)
            self.assertEqual(len(api.status_writes), 1)
            first = api.status["body"]
            snapshot = tick.status.parse(first, REPO)
            self.assertEqual((snapshot["last_success"], snapshot["remaining"], snapshot["used"], snapshot["cap"]),
                             (NOW, 4210, 2, 1))
            rows = {r["number"]: r for r in snapshot["rows"]}
            self.assertEqual(set(rows), {3, 4, 5, 6, 7, 99})
            self.assertEqual(rows[3]["waiting"], "Free slot")
            self.assertEqual(rows[3]["evidence"], f"https://github.com/{REPO}/actions/runs/73")
            self.assertEqual((rows[6]["head"], rows[6]["retries"]), ("a" * 40, "repair: 1"))
            self.assertNotIn("private", first)
            api.now = tick.parse_time("2026-01-03T02:05:00Z")
            sweeps["assign"] = {"result": "failure", "outputs": {"skipped": "3", "reasons": "4:private_text"}}
            tick.reconcile(api, ["owner"], sweeps)
            second = tick.status.parse(api.status["body"], REPO)
            self.assertEqual(second["last_success"], NOW)
            self.assertEqual(second["rows"][0]["since"], tick.iso(api.now))
            self.assertIn("Assignment checks incomplete", second["rows"][0]["reason"])
            self.assertEqual(api.status_writes[-1][:2], ("issues/100", "PATCH"))
            self.assertEqual(first.splitlines()[7:], api.status["body"].splitlines()[7:])

    def test_status_rejects_untrusted_cells_links_and_ambiguous_identity(self):
        api = Fixture()
        tick.reconcile(api, ["owner"], {})
        body = api.status["body"]
        for unsafe in (body.replace("Factory record", "copied issue title"),
                       body.replace(f"https://github.com/{REPO}/issues/99", "https://example.com/"),
                       body.replace("| — | [View]", "| private | [View]")):
            with self.assertRaises(ValueError):
                tick.status.parse(unsafe, REPO)
        api.rows["issues", "open"].append(dict(api.status, number=101))
        with self.assertRaisesRegex(ValueError, "ambiguous factory status"):
            tick.reconcile(api, ["owner"], {})
        self.assertEqual(len(api.status_writes), 1)

    def test_daily_rows_survive_event_wakes_without_republishing_user_edits(self):
        api = Fixture()
        from scripts.factory import status_signals as signals

        with patch.dict(os.environ, TICK_DAILY_SIGNALS="true"), \
                patch.object(signals.guardrail_report, "merged_changes", return_value=[(22, "guardrail tests")]), \
                patch.object(signals.control_failures, "signals", return_value={("tick", "retro / weekly", "timed_out"): 45}), \
                patch.object(signals.capability_probes, "credits", return_value="blocked"):
            tick.reconcile(api, ["owner"], {"assign": {"result": "success", "outputs": {"pat_status": "expiring"}}})
        body = api.status["body"]
        self.assertIn("| Owner setup | Could not verify", body)
        self.assertIn("| Owner PAT | Expires within 14 days", body)
        self.assertIn("| Guardrail change | Merged #22: guardrail tests", body)
        self.assertIn("| Repeated job failure | tick: retro / weekly (timed_out)", body)
        self.assertIn("| Planner credits | Credit limit reached", body)
        self.assertFalse(any(path.startswith("issues/79") for path, _, _ in api.writes))
        with patch.dict(os.environ, TICK_DAILY_SIGNALS="false"):
            tick.reconcile(api, ["owner"], {})
            self.assertEqual(api.status["body"], body)
            api.editor = {"__typename": "User", "databaseId": 7}
            with self.assertRaisesRegex(ValueError, "unverified factory status"):
                tick.reconcile(api, ["owner"], {})
        for unsafe in (body.replace("/pull/22)", "/pull/23)"), body.replace("guardrail tests", "free text"),
                       body.replace("retro / weekly", "untrusted"), body.replace("/actions/runs/45)", "/issues/45)")):
            with self.assertRaises(ValueError):
                tick.status.parse(unsafe, REPO)

    def test_guardrail_inventory_retries_original_window_after_failed_daily_samples(self):
        from scripts.factory import status_signals as signals

        api = Fixture()
        with patch.dict(os.environ, TICK_DAILY_SIGNALS="true"), patch.object(
            signals.guardrail_report, "merged_changes", side_effect=[RuntimeError(), ValueError(), [(16, "guardrail tests")], []]
        ) as changes:
            for day in (3, 4, 5, 6):
                api.now = api.now.replace(day=day)
                tick.reconcile(api, ["owner"], {})
                self.assertEqual(changes.call_args.args[1:], (api.now.replace(day=2 if day < 6 else 5), api.now))
                body = api.status["body"]
                if day < 5:
                    self.assertIn("Could not verify changes since 2026-01-02T02:00:00Z", body)
                    self.assertEqual(tick.status.parse(body, REPO)["sampled"], tick.iso(api.now))
                elif day == 5:
                    self.assertIn("Merged #16: guardrail tests", body)
                    self.assertNotIn(signals.GUARD_RETRY, body)

    def test_queue_failure_and_repair_are_durable_only_for_the_verified_pr_head(self):
        sha, other = "a" * 40, "b" * 40
        items = {6: ("PR", sha, "review")}
        def snapshot(reasons, prior=None):
            body = tick.status.render(REPO, items, prior or {}, NOW, True, 4000, 1, 3,
                                      {"watchdog": {"result": "success", "outputs": {"reasons": reasons}}}, "73")
            return tick.status.parse(body, REPO)
        codes = f"6:queue_failed:{sha} 6:queue_repair_sent:{sha} 6:queue_ci-core:{sha}:{other}"
        initial = snapshot(codes)
        row = initial["rows"][0]
        self.assertIn("GitHub removed this head after merge-group checks failed", row["reason"])
        self.assertIn("Repair requested for this head", row["reason"])
        self.assertIn("Failed merge-group check: ci-core", row["reason"])
        self.assertEqual((row["waiting"], row["action"]), ("Repair", "Copilot: repair failed merge-group checks"))
        self.assertEqual(snapshot(codes, initial), initial)
        deferred = snapshot("6:queue_unverified", initial)["rows"][0]
        self.assertIn("Queue history not verified", deferred["reason"])
        self.assertIn("GitHub removed this head after merge-group checks failed", deferred["reason"])
        self.assertIn("No repair request confirmed", snapshot(f"6:queue_failed:{sha}")["rows"][0]["reason"])
        self.assertEqual(snapshot("", initial)["rows"][0]["reason"], "Open pull request")
        for item in (("PR", other, "review"), ("Issue", None, "idea")):
            items[6] = item
            self.assertNotIn("merge-group", snapshot(codes, initial)["rows"][0]["reason"])

    def test_trusted_gate_status_names_only_a_verified_context_on_the_same_revision(self):
        api = Fixture()
        sha, base = "a" * 40, "b" * 40
        pr = pull(6, base={"ref": "main", "sha": base})
        api.rows["pulls", "open"] = [pr]
        def row(code, controller="watchdog"):
            tick.reconcile(api, ["owner"], {controller: {"result": "success", "outputs": {"reasons": code}}})
            return tick.status.parse(api.status["body"], REPO)["rows"][0]
        code = f"6:trusted_failed_review:{sha}:{base}"
        self.assertIn("Trusted check failed: factory/review", row(code)["reason"])
        self.assertEqual(row(f"6:trusted_unverified_privacy:{sha}:{base}")["action"],
                         "Factory: recheck the current PR head and base")
        self.assertIn("Trusted check evidence could not be verified",
                      row(f"6:trusted_unverified:{sha}:{base}")["reason"])
        for token in (code.replace(base, sha), code.replace(sha, base), code + ":extra",
                      code.replace("review", "untrusted-title"), "6:trusted_failed_review"):
            self.assertNotIn("factory/review", row(token)["reason"])
        self.assertNotIn("factory/review", row(code, "assign")["reason"])
        pr["base"]["sha"] = "c" * 40
        self.assertNotIn("factory/review", row(code)["reason"])

    def test_trusted_diagnostics_round_trip_only_for_live_pr_and_base(self):
        sha, base = "a" * 40, "b" * 40
        items = {6: ("PR", sha, "review")}

        def row(tokens, controller="watchdog"):
            sweep = {controller: {"result": "success", "outputs": {"reasons": tokens}}}
            text = tick.status.render(REPO, items, {}, NOW, True, 900, 1, 3, sweep, bases={6: base})
            return tick.status.parse(text, REPO)["rows"][0]

        for key, text in tick.status.TRUSTED_DIAGNOSTICS.items():
            with self.subTest(key=key):
                result = row(f"6:{key}:{sha}:{base}")
                self.assertIn(text, result["reason"])
                self.assertEqual(result["waiting"], "Trusted checks" if "_blocked_" in key else "Review and checks")
        warning = f"6:trusted_warned_invariants:env_unverified:{sha}:{base}"
        missing = f"6:trusted_warned_plan-scope:plan_missing:{sha}:{base}"
        self.assertIn("env_unverified", row(f"{warning} {missing}")["reason"])
        self.assertIn("plan_missing", row(f"{warning} {missing}")["reason"])
        for invalid in (warning.replace(base, sha), warning.replace(sha, base), warning + ":extra",
                        warning.replace("env_unverified", "private-text"), warning.replace("invariants", "review")):
            self.assertEqual(row(invalid)["reason"], "Open pull request")
        self.assertNotIn("env_unverified", row(warning, "assign")["reason"])

    def test_idle_ignores_forged_markers_duplicate_signals_do_not_write(self):
        api = Fixture()
        api.rows["issues", "open"].extend([issue(2, body=tick.REPORT_MARKER),
                                           issue(3, title="Decisions", body=tick.INBOX_MARKER)])
        api.rows["issues/99/comments", None] = [{"user": HUMAN, "body": tick.MARKER + "\nforged"}]
        for _ in range(2):
            self.assertFalse(tick.reconcile(api, ["owner"], {}))
        self.assertEqual(len(api.writes), 1)
        self.assertEqual(api.writes[0][:2], ("issues/99/comments", "POST"))
        self.assertIn("Keep watchdog state", api.report["body"])

    def test_create_compatible_report_once_on_fresh_repo(self):
        api = Fixture()
        api.rows["issues", "open"] = []
        for _ in range(2):
            self.assertFalse(tick.reconcile(api, ["owner"], {}))
        self.assertEqual([w[:2] for w in api.writes], [("issues", "POST"), ("issues/99/comments", "POST")])
        self.assertEqual(tick.report_state(api.writes[0][2]), {})

    def test_all_queue_types_use_actual_transitions_not_issue_edits_or_poll_time(self):
        api = Fixture()
        api.rows["issues", "open"] += [
            issue(1, ["plan:posted"]), issue(2, assignees=[AGENT]), issue(3, ["needs:decision"]),
            issue(4, user=BOT, title="Decisions", body=tick.INBOX_MARKER),
        ]
        api.rows["issues/1/events", None] = [labeled("plan:posted")]
        api.rows["issues/2/events", None] = [{"event": "assigned", "assignee": AGENT, "created_at": DONE}]
        api.rows["issues/3/events", None] = [labeled("needs:decision", START)]
        api.rows["issues/4/comments", None] = [dict(user=BOT, created_at=PLAN_TIME, updated_at=PLAN_TIME,
            body=f"Choice\n\nSource: https://github.com/{REPO}/issues/3#issuecomment-6\n\n<!-- factory-decision:v2:6 -->")]
        api.rows["pulls", "open"] = [pull(5), pull(6, user={"id": tick.DEPENDABOT_ID, "login": "dependabot[bot]"})]
        api.rows["issues/5/timeline", None] = [{"event": "ready_for_review", "created_at": DONE}]
        self.assertTrue(tick.reconcile(api, ["owner"], {}))
        body = api.writes[-1][2]
        expected = [(tick.PLAN, PLAN_TIME, 120), (tick.ASSIGNED, DONE, 60), (tick.PR, DONE, 1560),
                    (tick.DECISION, START, 1560), (tick.CARD, PLAN_TIME, 120), (tick.DEPENDABOT, START, 1560)]
        for kind, last, age in expected:
            self.assertIn(f"| {kind} | {last} | {age} min", body)

    def test_closed_progress_survives_an_idle_tick_without_fake_advancement(self):
        api = Fixture()
        api.rows["issues", "closed"] = [issue(7, pull_request={})]
        api.closed["pulls/7"] = pull(7, state="closed", merged_at=DONE)
        self.assertFalse(tick.reconcile(api, ["owner"], {}))
        api.rows["issues", "closed"] = []
        self.assertFalse(tick.reconcile(api, ["owner"], {}))
        self.assertEqual(len(api.writes), 1)
        self.assertIn(f"| {tick.PR} | {DONE} | — |", api.writes[0][2])

    def test_four_hour_stall_selects_oldest_item_not_oldest_queue_or_last_edit(self):
        api = Fixture()
        api.now = tick.parse_time("2026-01-03T03:59:59Z")
        api.rows["issues", "open"] += [issue(8, ["plan:posted"]), issue(9, ["plan:posted"]),
                                       issue(4, ["needs:decision"]), issue(2, ["plan:posted", "blocked"])]
        for n in (8, 9):
            api.rows[f"issues/{n}/events", None] = [labeled("plan:posted", PLAN_TIME if n == 9 else DONE)]
        api.rows["issues/4/events", None] = [labeled("needs:decision", START)]
        api.rows["issues/2/events", None] = [labeled("plan:posted", START)]
        api.rows["pulls", "open"] = [pull(1, updated_at=START)]
        api.rows["issues/1/timeline", None] = [{"event": "ready_for_review", "created_at": DONE}]
        with patch.object(tick, "publish_stall") as publish:
            tick.reconcile(api, ["owner"], {})
            publish.assert_not_called()
            api.now = tick.parse_time("2026-01-03T04:00:00Z")
            tick.reconcile(api, ["owner"], {})
            publish.assert_called_once_with(api, 9, tick.parse_time(PLAN_TIME), tick.PLAN)
            api.rows["issues", "open"].append(issue(17, ["plan:posted"]))  # Unknown entry time.
            tick.reconcile(api, ["owner"], {})
            publish.assert_called_once()

    def test_new_head_resets_incident_clock_without_counting_comments_as_progress(self):
        api = Fixture()
        pr = pull(7, updated_at=START)
        api.rows["pulls", "open"] = [pr]
        with patch.object(tick, "publish_stall") as publish:
            tick.reconcile(api, ["owner"], {})
            publish.assert_called_once_with(api, 7, tick.parse_time(START), tick.PR)
            publish.reset_mock()
            pr["updated_at"] = NOW
            tick.reconcile(api, ["owner"], {})
            publish.assert_called_once_with(api, 7, tick.parse_time(START), tick.PR)
            publish.reset_mock()
            pr["head"]["sha"] = "b" * 40
            tick.reconcile(api, ["owner"], {})
            publish.assert_not_called()
            api.now = tick.parse_time("2026-01-03T06:00:00Z")
            tick.reconcile(api, ["owner"], {})
            publish.assert_called_once_with(api, 7, tick.parse_time(NOW), tick.PR)

    def test_assignment_alert_ends_when_link_found_and_excludes_untrusted_work(self):
        api = Fixture()
        api.rows["issues", "open"].extend((issue(3, assignees=[AGENT]),
                                           issue(4, ["plan:posted"], user=HUMAN | {"login": "outside"})))
        api.rows["issues/3/events", None] = [{"event": "assigned", "assignee": AGENT, "created_at": START}]
        api.rows["issues/4/events", None] = [labeled("plan:posted", START)]
        api.rows["pulls", "open"] = [pull(1, updated_at=START, user=HUMAN | {"login": "outside"})]
        with patch.object(tick, "publish_stall") as publish:
            tick.reconcile(api, ["owner"], {})
            publish.assert_called_once_with(api, 3, tick.parse_time(START), tick.ASSIGNED)
            api.links.append({"number": 7, "createdAt": DONE, "state": "MERGED", "repository": {"nameWithOwner": REPO},
                              "author": {"login": "copilot-swe-agent"}, "headRefName": "branch"})
            tick.reconcile(api, ["owner"], {})
            publish.assert_called_once()

    def test_queue_ages_restart_on_real_eligibility_changes(self):
        api = Fixture()
        api.rows["issues", "open"].append(issue(1, ["plan:posted"]))
        api.rows["issues/1/events", None] = [labeled("plan:posted", START),
            {"event": "unassigned", "created_at": DONE, "assignee": HUMAN}]
        api.rows["pulls", "open"] = [pull(5)]
        api.rows["issues/5/timeline", None] = [labeled("factory:parked", PLAN_TIME, event="unlabeled")]
        self.assertTrue(tick.reconcile(api, ["owner"], {}))
        body = api.writes[-1][2]
        self.assertIn(f"| {tick.PLAN} | {DONE} | 60 min", body)
        self.assertIn(f"| {tick.PR} | {PLAN_TIME} | 120 min", body)

    def test_only_submitted_trusted_reviews_on_live_head_advance_pr_progress(self):
        for author, kind in [(AGENT, tick.PR), ({"id": tick.DEPENDABOT_ID}, tick.DEPENDABOT)]:
            with self.subTest(kind=kind):
                api = Fixture()
                api.rows["pulls", "open"] = [pull(5, user=author)]
                review = {"event": "reviewed", "state": "approved", "user": HUMAN | {"type": "User"},
                          "submitted_at": DONE, "commit_id": "a" * 40}
                timeline = api.rows["issues/5/timeline", None] = [
                    review | {"commit_id": "b" * 40}, review | {"state": "pending"},
                    review | {"user": HUMAN | {"type": "Bot"}},
                    {"event": "committed", "committer": {"date": NOW}},
                ]
                tick.reconcile(api, ["owner"], {})
                self.assertIn(f"| {kind} | {START} |", api.writes[-1][2])
                timeline.append(review)
                tick.reconcile(api, ["owner"], {})
                tick.reconcile(api, ["owner"], {})
                self.assertIn(f"| {kind} | {DONE} |", api.writes[-1][2])
                self.assertEqual(len(api.writes), 2)

    def test_forks_paused_work_and_existing_links_do_not_keep_tick_alive(self):
        api = Fixture()
        api.rows["issues", "open"] += [issue(2, assignees=[AGENT]), issue(4, ["plan:posted", "factory:parked"])]
        api.rows["pulls", "open"] = [pull(5, head={"repo": {"full_name": "fork/synthetic"}, "ref": "copilot/test",
                                                   "sha": "a" * 40}),
                                     pull(6, labels=[{"name": "factory:halt"}])]
        api.rows["issues/2/events", None] = [{"event": "assigned", "assignee": AGENT, "created_at": PLAN_TIME}]
        api.links.append({"createdAt": DONE, "author": {"login": "copilot-swe-agent"}, "number": 7,
                          "state": "MERGED", "headRefName": "branch", "repository": {"nameWithOwner": REPO}})
        self.assertFalse(tick.reconcile(api, ["owner"], {}))
        api.links[0]["createdAt"] = START  # A previous assignment cannot consume this reservation.
        self.assertTrue(tick.reconcile(api, ["owner"], {}))

    def test_local_failure_isolated_reported_and_retried(self):
        api = Fixture()
        api.rows["issues", "open"] += [None, issue(17, ["plan:posted"]), issue(18, ["plan:posted"])]
        api.rows["issues/18/events", None] = [labeled("plan:posted")]
        sweeps = {"decisions": {"result": "failure", "outputs": {"skipped": "32 private@value"}},
                  "watchdog": {"result": "success", "outputs": {"skipped": "runner"}},
                  "retro": {"result": "success", "outputs": {"skipped": "retro"}}}
        with self.assertRaisesRegex(ValueError, "incomplete factory status inventory"):
            tick.reconcile(api, ["owner"], sweeps)
        body = api.writes[0][2]
        self.assertIn("inventory: #17", body)
        self.assertIn("inventory: unidentified item", body)
        self.assertIn("decisions: #32", body)
        self.assertIn("watchdog: runner", body)
        self.assertIn("retro: retro", body)
        self.assertNotIn("private@value", body)
        self.assertIn("120 min", body)

    def test_file_backed_pages_and_retries_count_every_request(self):
        api = tick.API(REPO)
        pages = []
        replies = [
            (429, {"Retry-After": "9"}, {}), (503, {}, {}),
            (403, {}, {"message": "secondary rate limit"}), (200, {}, ["payload" * 1000] * 100),
            (200, {}, ["last"]),
        ]

        def gh(args, **kw):
            status, headers, body = replies.pop(0)
            self.assertNotIn("payload", " ".join(args))
            pages.append(parse_qs(urlsplit(args[-1]).query)["page"][0])
            output = kw["stdout"]
            output.write(f"HTTP/2.0 {status} Status\r\nDate: Sat, 03 Jan 2026 02:00:00 GMT\r\n".encode())
            for key, value in headers.items():
                output.write(f"{key}: {value}\r\n".encode())
            output.write(b"\r\n" + json.dumps(body).encode())
            return type("Response", (), {"returncode": int(status >= 400)})()

        with (patch.object(tick.subprocess, "run", gh), patch.object(tick.time, "sleep") as sleep,
              patch.object(tick.tempfile, "TemporaryFile", side_effect=io.BytesIO) as page_files):
            entries = list(api.pages("issues", state="open"))
        self.assertEqual((len(entries), entries[-1], api.calls), (101, "last", 5))
        self.assertEqual(pages, ["1"] * 4 + ["2"])
        self.assertEqual(page_files.call_count, 5)
        self.assertEqual([c.args[0] for c in sleep.call_args_list], [9, 2, 240])
        self.assertEqual(api.now, tick.parse_time(NOW))
        total = tick.budget(api, {"watchdog": {"outputs": {"api_calls": "2 5", "gh_operations": "1 4"}},
                                  "assign": {"outputs": {"gh_operations": "19"}}})
        self.assertIn("12 counted", total)
        self.assertIn("1 sweeps without counts", total)
        self.assertIn("gh operations: 24", total)

    def test_http_date_throttle_and_non_rate_forbidden(self):
        now = tick.parse_time(NOW)
        self.assertEqual(tick.retry_delay(403, {"Retry-After": "Sat, 03 Jan 2026 02:00:12 GMT"},
                                          io.BytesIO(), 0, now), 12)
        self.assertIsNone(tick.retry_delay(403, {}, io.BytesIO(b"forbidden"), 0, now))

    def test_long_throttle_stops_later_items_without_another_request(self):
        for status in (429, 503):
            with self.subTest(status=status):
                api = tick.API(REPO)

                def gh(args, **kw):
                    kw["stdout"].write(f"HTTP/2.0 {status} Error\r\nRetry-After: 601\r\n\r\n{{}}".encode())
                    return type("Response", (), {"returncode": 1})()

                with (patch.object(tick.subprocess, "run", gh), patch.object(tick.time, "sleep") as sleep,
                      patch.object(tick.tempfile, "TemporaryFile", side_effect=io.BytesIO)):
                    for path in ["issues/1", "issues/2"]:
                        with self.assertRaises(RuntimeError):
                            api.call(path)
                self.assertEqual(api.calls, 1)
                sleep.assert_not_called()

    def test_cli_writes_false_only_after_complete_idle_inventory(self):
        for ref, result, want in [("main", False, "false"), ("main", ValueError(), "true"),
                                  ("elsewhere", False, "true")]:
            with (self.subTest(ref=ref, result=result), patch("builtins.open", mock_open()) as output,
                  redirect_stdout(io.StringIO())):
                env = {"GH_REPO": REPO, "FACTORY_ALLOWED_AUTHORS": '["owner"]',
                       "GITHUB_OUTPUT": "actions-output", "GITHUB_REF": f"refs/heads/{ref}"}
                with patch.dict(os.environ, env, clear=True), patch.object(tick, "reconcile", side_effect=[result]) as run:
                    self.assertEqual(tick.main(), int(want == "true"))
                output.assert_called_once_with("actions-output", "a", encoding="utf-8")
                output().write.assert_called_once_with(f"pending={want}\n")
                self.assertEqual(run.called, ref == "main")

    def test_restart_retries_through_reset_and_retry_after_but_never_past_cap(self):
        now = int(tick.parse_time(NOW).timestamp())
        replies = [
            (403, {"X-RateLimit-Remaining": "0", "X-RateLimit-Reset": str(now + 12), "Retry-After": "9"}),
            (503, {"Retry-After": "7"}), (502, {}),
        ]
        for final in (204, 503):
            with self.subTest(final=final):
                api = tick.API(REPO)
                pending = iter([*replies, (final, {})])

                def gh(args, **kw):
                    self.assertEqual(args, ["gh", "api", "--include", "--method", "POST",
                                     f"repos/{REPO}/{tick.TICK_DISPATCH}", "--input", "-"])
                    self.assertEqual(json.loads(kw["input"]), {"ref": "main"})
                    status, headers = next(pending)
                    out = kw["stdout"]
                    out.write(f"HTTP/2 {status}\r\nDate: Sat, 03 Jan 2026 02:00:00 GMT\r\n".encode())
                    for name, value in headers.items():
                        out.write(f"{name}: {value}\r\n".encode())
                    out.write(b"\r\n")
                    return type("Response", (), {"returncode": int(status >= 400)})()

                with (patch.object(tick.subprocess, "run", gh), patch.object(tick.time, "sleep") as sleep,
                      patch.object(tick.tempfile, "TemporaryFile", side_effect=io.BytesIO)):
                    if final == 204:
                        api.call(tick.TICK_DISPATCH, "POST", {"ref": "main"})
                    else:
                        with self.assertRaises(RuntimeError):
                            api.call(tick.TICK_DISPATCH, "POST", {"ref": "main"})
                    self.assertEqual([c.args[0] for c in sleep.call_args_list], [13, 7, 4])
                    self.assertEqual(api.calls, 4)

    def test_low_budget_defers_status_without_turning_idle_into_pending(self):
        api = Fixture()
        api.calls = 0
        sweeps = {"retro": {"result": "skipped"}, "watchdog": {"result": "success"},
                  "budget": {"result": "success", "outputs": {"reporting": "false"}}}
        env = {"GH_REPO": REPO, "FACTORY_ALLOWED_AUTHORS": '["owner"]', "GITHUB_REF": "refs/heads/main",
               "GITHUB_OUTPUT": "actions-output", "TICK_SWEEPS": json.dumps(sweeps), "TICK_REPORTING": "false"}
        with (patch.dict(os.environ, env, clear=True), patch.object(tick, "API", return_value=api),
              patch("builtins.open", mock_open()) as output, redirect_stdout(io.StringIO())):
            self.assertEqual(tick.main(), 0)
            output().write.assert_called_once_with("pending=false\n")
            self.assertEqual(api.status_writes, [])
            self.assertNotIn("Sweep failures", api.writes[0][2])

    def test_budget_appended_to_job_summary_not_watchdog_report(self):
        readings = {"assign": {"result": "success", "outputs": {"api_calls": "7", "gh_operations": "3"}}}
        env = {"GH_REPO": REPO, "FACTORY_ALLOWED_AUTHORS": '["owner"]', "GITHUB_REF": "refs/heads/main",
               "GITHUB_OUTPUT": "actions-output", "GITHUB_STEP_SUMMARY": "step-summary",
               "TICK_SWEEPS": json.dumps(readings)}
        api = Fixture()
        api.calls = 5
        with (patch.dict(os.environ, env, clear=True), patch.object(tick, "API", return_value=api),
              patch("builtins.open", mock_open()) as files, redirect_stdout(io.StringIO())):
            self.assertEqual(tick.main(), 0)
        files.assert_called_with("step-summary", "a", encoding="utf-8")
        summary = files().write.call_args.args[0]
        self.assertIn("12 counted", summary)
        self.assertIn("gh operations: 3", summary)
        self.assertNotIn("Tick API calls:", api.writes[0][2])
