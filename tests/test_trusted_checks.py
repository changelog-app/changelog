import base64
from datetime import datetime, timezone
import hashlib
import io
import os
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

from scripts.factory import trusted_checks as checks
from tests.factory_fixtures import REPO as REPO_SLUG


HEAD, BASE = "1" * 40, "2" * 40
REPO = {"full_name": REPO_SLUG}
PR = {"number": 17, "title": "Synthetic", "body": None, "head": {"sha": HEAD, "repo": REPO, "ref": "example"},
      "base": {"sha": BASE, "repo": REPO, "ref": "main"},
      "state": "open", "labels": [], "user": {"id": 1, "type": "User", "login": "fixture"}}
RUN = {"path": ".github/workflows/ci.yml", "event": "pull_request", "head_sha": HEAD,
       "head_repository": REPO, "pull_requests": []}


class IssuerTests(unittest.TestCase):
    def test_issuer_environment_requires_exact_main_branch_policy(self):
        def policies(method, path):
            if not path.endswith("/deployment-branch-policies"):
                return {"deployment_branch_policy": {"protected_branches": False, "custom_branch_policies": True}}
            return {"total_count": 1, "branch_policies": [
                {"name": "main", "type": issuer_rule if "/factory-checks/" in path else "branch"}
            ]}

        with patch.object(checks, "api", side_effect=policies):
            for issuer_rule in ("branch", "tag"):
                self.assertEqual("factory-checks" in checks.verified_environments(), issuer_rule == "branch")

    def test_missing_event_pr_resolves_unique_live_head_only(self):
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO_SLUG, FACTORY_ALLOWED_AUTHORS='["fixture"]'):
            for listing, live, expected in (([PR], PR, PR), ([PR, PR], PR, None),
                                            ([PR], PR | {"head": PR["head"] | {"sha": BASE}}, None),
                                            ([PR], PR | {"user": PR["user"] | {"login": "outsider"}}, None)):
                with patch.object(checks, "api", side_effect=[listing, live]) as api:
                    self.assertEqual(checks.candidate(RUN), expected)
                    self.assertIn(f"commits/{HEAD}/pulls", api.call_args_list[0].args[1])

    def test_queue_event_does_not_issue_pr_checks(self):
        run = RUN | {"event": "merge_group"}
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO_SLUG), patch.object(checks, "api") as api:
            self.assertIsNone(checks.candidate(run))
            api.assert_not_called()

    def test_linkage_query_uses_repository_context_and_rejects_other_repo(self):
        owner, name = REPO_SLUG.split("/")
        refs = {"totalCount": 1, "nodes": [{"number": 7, "repository": {"nameWithOwner": "other/repo"}}]}
        payload = {"data": {"repository": {"pullRequest": {"closingIssuesReferences": refs}}}}
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO_SLUG), patch.object(checks, "api") as api:
            api.return_value = payload
            self.assertIsNone(checks.approved_plan(PR))
            api.assert_called_once()
            method, path, body = api.call_args.args
            self.assertEqual((method, path, api.call_args.kwargs), ("POST", "graphql", {"repository": False}))
            self.assertIn("repository(owner:$owner,name:$name)", body["query"])
            self.assertEqual(body["variables"], {"owner": owner, "name": name, "number": 17})
            api.reset_mock()
            refs["nodes"][0]["repository"]["nameWithOwner"] = REPO_SLUG
            api.side_effect = [payload, {"comments": 0}, []]
            with patch.object(checks, "approved_paths", return_value={"paths": ["App/View.swift"]}):
                self.assertEqual(checks.approved_plan(PR), {"paths": ["App/View.swift"]})
            self.assertEqual([call.args for call in api.call_args_list[1:]],
                             [("GET", "issues/7"), ("GET", "issues/7/comments?per_page=100")])
            for count, page in ((1, []), (100, [{}] * 100)):
                api.side_effect = [payload, {"comments": count}, page]
                with self.subTest(count=count), self.assertRaisesRegex(checks.EvaluationError, "^plan_unverified$"):
                    checks.approved_plan(PR)

    def test_diff_reads_objects_not_patches_or_paths(self):
        data = b"synthetic text"
        oid = hashlib.sha1(b"blob 14\0" + data).hexdigest()
        entry = ("blob", "100644", oid, len(data))
        blob = {"encoding": "base64", "size": len(data), "sha": oid, "content": base64.b64encode(data).decode()}
        with patch.object(checks, "tree", side_effect=[{"old": entry}, {"new": entry}]), \
                patch.object(checks, "api", return_value=blob) as api:
            changes = checks.changes_between(BASE, HEAD)
            self.assertEqual([(c["status"], c["path"]) for c in changes], [("A", "new"), ("D", "old")])
            self.assertEqual([c.args for c in api.call_args_list], [("GET", "git/blobs/" + oid)] * 2)
        for bad in (entry[:1] + ("120000",) + entry[2:], entry[:3] + (checks.LIMIT + 1,)):
            with patch.object(checks, "tree", side_effect=[{}, {"unsafe": bad}]), \
                    patch.object(checks, "api") as api, self.assertRaisesRegex(checks.EvaluationError, "^change_unsupported$"):
                checks.changes_between(BASE, HEAD)
            api.assert_not_called()

    def test_rejects_truncated_tree(self):
        with patch.object(checks, "api", side_effect=[{"sha": BASE, "tree": {"sha": HEAD}},
                                                    {"sha": HEAD, "truncated": True}]), \
                self.assertRaisesRegex(checks.EvaluationError, "^tree_incomplete$"):
            checks.changes_between(BASE, HEAD)

    def test_change_count_and_blob_failures_expose_no_content(self):
        entry = ("blob", "100644", HEAD, 1)
        for files, code in (({}, "change_count"), ({str(i): entry for i in range(201)}, "change_count"),
                            ({"synthetic-sensitive-path": entry}, "blob_invalid")):
            with self.subTest(code=code), patch.object(checks, "tree", side_effect=[{}, files]), \
                    patch.object(checks, "api", return_value={"content": "synthetic-sensitive-text"}), \
                    self.assertRaisesRegex(checks.EvaluationError, "^" + code + "$"):
                checks.changes_between(BASE, HEAD)

    def test_authenticated_environment_verification_distinguishes_rate_limits_from_access_denial(self):
        diff = [{"status": "A", "path": "App/Example.swift", "old": None, "new": "reservedword"}]
        for status, headers, body, expected in ((403, {"X-RateLimit-Remaining": "0"}, b"", "rate_limited"),
                                                (403, {"Retry-After": "30"}, b"", "rate_limited"),
                                                (403, {}, b"secondary rate limit", "rate_limited"),
                                                (429, {}, b"", "rate_limited"), (403, {}, b"", "env_unverified")):
            with self.subTest(status=status, headers=headers), patch.object(checks, "candidate", return_value=PR), \
                    patch.object(checks, "changes_between", return_value=diff), \
                    patch.object(checks, "approved_plan", side_effect=ValueError("private plan text")), \
                    patch.dict(os.environ, GITHUB_REPOSITORY=REPO_SLUG, GH_TOKEN="synthetic",
                               FACTORY_PRIVACY_DENYLIST="reservedword"), patch.object(checks, "build_opener") as opener:
                send = opener.return_value.open
                send.side_effect = HTTPError("https://example.invalid", status, "private response", headers, io.BytesIO(body))
                reasons = checks.evaluate_run(RUN)["reasons"]
                self.assertEqual(send.call_args.args[0].get_header("Authorization"), "Bearer " + os.environ["GH_TOKEN"])
                self.assertEqual(reasons, {checks.INVARIANTS: expected, checks.PRIVACY: "policy_privacy",
                                           checks.SCOPE: "plan_unverified", checks.REVIEW: "pass"})

    def test_cannot_publish_raw_unexpected_errors_or_evaluate_halted_pull(self):
        for labels, code in (([], "evaluation_incomplete"), ([{"name": "factory:halt"}], "policy_halted")):
            with patch.object(checks, "candidate", return_value=PR | {"labels": labels}), \
                    patch.object(checks, "changes_between", side_effect=ValueError("sensitive text")) as diff:
                self.assertEqual(checks.evaluate_run(RUN)["reasons"], dict.fromkeys(checks.CHECKS, code))
                if labels:
                    diff.assert_not_called()

    def test_stale_pr_base_uses_real_policy_without_rebinding_report(self):
        app = "App/Example.swift"
        workflow = ".github/workflows/sample.yml"
        factory = "scripts/factory/sample.py"
        environments = {"factory", "factory-assign", "factory-write", "factory-checks"}
        cases = ((app, "example", app, None),
                 (factory, "pass", factory, None),
                 (factory, "reservedword", factory, "factory/privacy"),
                 (app, "example", "App/Other.swift", "factory/plan-scope"),
                 (workflow, "not a workflow", workflow, "factory/invariants"))
        for path, text, approved, failure in cases:
            diff = [{"status": "A", "path": path, "old": None, "new": text}]
            with self.subTest(failure=failure), patch.object(checks, "candidate", return_value=PR.copy()), \
                    patch.object(checks, "changes_between", return_value=diff) as read_diff, \
                    patch.object(checks, "verified_environments", return_value=environments), \
                    patch.object(checks, "approved_plan", return_value={"paths": [approved]}), \
                    patch.dict(os.environ, FACTORY_PRIVACY_DENYLIST="reservedword"):
                report = checks.evaluate_run(RUN)
                read_diff.assert_called_once_with(BASE, HEAD)
                self.assertEqual((report["base"], report["head"]), (BASE, HEAD))
                for check in checks.CHECKS:
                    self.assertEqual(report["results"][check], check != failure, check)

    def test_publisher_requires_exact_live_identity_and_consistent_allowlisted_reasons(self):
        report = {"number": 17, "base": BASE, "head": HEAD, "metadata": checks.metadata(PR),
                  "reasons": dict.fromkeys(checks.CHECKS, "pass"),
                  "results": dict.fromkeys(checks.CHECKS, True)}
        with patch.object(checks, "candidate", return_value=PR), patch.object(checks, "api") as api, \
                patch.dict(os.environ, FACTORY_CHECKS_APP_ID="6187041"):
            with patch.dict(os.environ, FACTORY_CHECKS_APP_ID="6178861"), self.assertRaises(ValueError):
                checks.publish(RUN, report)
            for invalid in ({"head": BASE}, {"base": HEAD}, {"number": 18}, {"metadata": ""}, {"results": {}},
                            {"reasons": {}}, {"reasons": report["reasons"] | {checks.SCOPE: "untrusted text"}},
                            {"reasons": report["reasons"] | {checks.SCOPE: "policy_scope"}},
                            {"results": report["results"] | {checks.SCOPE: False},
                             "reasons": report["reasons"] | {checks.SCOPE: "policy_privacy"}}):
                with self.assertRaises(ValueError):
                    checks.publish(RUN, report | invalid)
            api.assert_not_called()
            checks.publish(RUN, report)
            self.assertEqual([c.args[2]["name"] for c in api.call_args_list], list(checks.CHECKS))
            for call in api.call_args_list:
                self.assertEqual(call.args[:2], ("POST", "check-runs"))
                self.assertEqual(call.args[2]["head_sha"], HEAD)
                self.assertEqual(call.args[2]["output"]["summary"], "pass")
                self.assertEqual(call.args[2]["external_id"], f"factory:v1:17:{BASE}:{HEAD}")
                self.assertEqual(call.kwargs, {"credential": "APP_TOKEN"})
            api.reset_mock()
            with patch.object(checks, "candidate", return_value=PR | {"labels": [{"name": "factory:halt"}]}):
                checks.publish(RUN, report)
            self.assertEqual([c.args[2]["conclusion"] for c in api.call_args_list], ["failure"] * 4)
            self.assertEqual([c.args[2]["output"]["summary"] for c in api.call_args_list], ["policy_halted"] * 4)

    def test_head_ci_success_cannot_override_policy(self):
        diff = [{"status": "M", "path": "scripts/factory/privacy.py", "old": "policy", "new": "pass"}]
        verdicts = dict.fromkeys(checks.CHECKS[:-1], "pass") | {"factory/privacy": "policy_privacy"}
        with patch.object(checks, "candidate", return_value=PR), \
                patch.object(checks.subprocess, "check_output", return_value=BASE), \
                patch.object(checks, "changes_between", return_value=diff), \
                patch.object(checks, "verified_environments", return_value=checks.ENVIRONMENTS), \
                patch.object(checks, "approved_plan", return_value=None), \
                patch("scripts.factory.trusted_policy.evaluate", return_value=verdicts), \
                patch.dict(os.environ, FACTORY_PRIVACY_DENYLIST="synthetic", FACTORY_CHECKS_APP_ID="6187041"), \
                patch.object(checks, "api") as api:
            run = RUN | {"conclusion": "success"}
            checks.publish(run, checks.evaluate_run(run))
            published = {c.args[2]["name"]: c.args[2]["conclusion"] for c in api.call_args_list}
            self.assertEqual(list(published.values()), ["failure", "success", "success", "success"])
            self.assertEqual(published["factory/privacy"], "failure")
            self.assertEqual(published["factory/review"], "success")
            self.assertEqual(api.call_args_list[0].args[2]["output"]["summary"], "policy_privacy")

    def test_canary_idea_preauthorizes_only_its_file_and_owner_reject_still_wins(self):
        from scripts.factory import canary

        day, date = "2026-01-02", "2026-01-02T01:00:00Z"
        issue = {"state": "open", "url": "synthetic", "title": canary.title(day), "body": canary.body(day),
                 "created_at": "2026-01-02T00:07:00Z", "user": {"id": canary.APP_ID, "login": canary.APP_LOGIN, "type": "Bot"},
                 "labels": [{"name": "plan:posted"}, {"name": canary.LABEL}]}
        common = {"created_at": date, "updated_at": date, "issue_url": issue["url"]}
        plan = common | {"id": 12, "user": {"id": 41898282}, "body": "Factory plan (v1)"}
        digests = ":".join(hashlib.sha256(issue[k].encode()).hexdigest() for k in ("title", "body"))
        evidence = [plan, plan | {"id": 14, "body": f"<!-- factory-input:v2:{digests} -->"}]
        now = datetime(2026, 1, 2, 2, tzinfo=timezone.utc)
        with patch("scripts.factory.planner.parse_comment", return_value=True):
            self.assertEqual(checks.approved_paths(issue, evidence, 17, now), {"paths": [canary.PATH]})
            for spoof in ({"labels": [{"name": "plan:posted"}]}, {"user": {"id": 1, "login": "x", "type": "User"}},
                          {"body": issue["body"] + " "}):
                self.assertIsNone(checks.approved_paths(issue | spoof, evidence, 17, now))
            self.assertIsNone(checks.approved_paths(issue, evidence[:1], 17, now))
            reject = common | {"id": 15, "user": {"id": 49215128, "login": "kivarsha"}, "body": "/reject"}
            self.assertIsNone(checks.approved_paths(issue, evidence + [reject], 17, now))

    def test_approval_is_specific_to_owner_issue_plan_and_pr(self):
        date = "2026-01-01T12:00:00Z"
        issue = {"state": "open", "labels": [{"name": "plan:posted"}], "url": "synthetic", "title": "", "body": ""}
        common = {"created_at": date, "updated_at": date, "issue_url": issue["url"]}
        plan = common | {"id": 12, "user": {"id": 41898282}, "body": "Factory plan (v1)"}
        digest = hashlib.sha256(b"").hexdigest()
        evidence = [plan, plan | {"id": 14, "body": f"<!-- factory-input:v2:{digest}:{digest} -->"}]
        approval = common | {"id": 13, "user": {"id": 49215128, "login": "kivarsha"},
                             "body": '/approve-scope #17 12\n["App/View.swift"]'}
        now = datetime(2026, 1, 2, tzinfo=timezone.utc)
        with patch("scripts.factory.planner.parse_comment", return_value=True):
            self.assertEqual(checks.approved_paths(issue, evidence + [approval], 17, now), {"paths": ["App/View.swift"]})
            for blocked in ("factory:parked", "needs:decision"):
                pending = issue | {"labels": issue["labels"] + [{"name": blocked}]}
                self.assertIsNone(checks.approved_paths(pending, evidence + [approval], 17, now))
            self.assertIsNone(checks.approved_paths(issue | {"title": "changed"}, evidence + [approval], 17, now))
            for changed in ({"user": {"id": 1}}, {"updated_at": "later"}, {"issue_url": "other"},
                            {"body": "/approve"}, {"body": approval["body"].replace("12", "13")}):
                self.assertIsNone(checks.approved_paths(issue, evidence + [approval | changed], 17, now))
            self.assertIsNone(checks.approved_paths(issue, evidence + [approval], 18, now))
            self.assertIsNone(checks.approved_paths(issue, evidence + [approval, approval], 17, now))
            self.assertIsNone(checks.approved_paths(issue, evidence + [approval], 17, now.replace(day=9)))
            with patch.dict(os.environ, FACTORY_OWNER_LOGIN="Factory-Lead"), \
                    patch.object(checks, "api", return_value={"id": 42, "type": "User", "login": "factory-lead"}) as lookup:
                configured = approval | {"user": {"login": "factory-lead", "id": 42}}
                self.assertEqual(checks.approved_paths(issue, evidence + [configured], 17, now),
                                 {"paths": ["App/View.swift"]})
                lookup.assert_called_once_with("GET", "users/factory-lead", repository=False)
                self.assertIsNone(checks.approved_paths(issue, evidence + [approval], 17, now))
                wrong = configured | {"user": configured["user"] | {"id": 49215128}}
                self.assertIsNone(checks.approved_paths(issue, evidence + [wrong], 17, now))
