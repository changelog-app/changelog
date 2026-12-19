import os


REPO = os.environ.get("GITHUB_REPOSITORY") or "example/changelog"
# #409 timeline: the 20:08:18Z Copilot session died after 9 s; the PR then read "session running" for hours.
FAILED_SESSION = [{"event": e, "created_at": t, "performed_via_github_app": {"id": 1143301}} for e, t in (
    ("copilot_work_started", "2026-12-18T15:38:30Z"), ("copilot_work_finished", "2026-12-18T15:41:15Z"),
    ("copilot_work_started", "2026-12-18T20:08:18Z"), ("copilot_work_finished_failure", "2026-12-18T20:08:27Z"))]
RESTARTED = {"event": "copilot_work_started", "created_at": "2026-12-18T21:19:36Z", "performed_via_github_app": {"id": 1143301}}
SUCCEEDED = RESTARTED | {"event": "copilot_work_finished", "created_at": "2026-12-18T21:28:31Z"}
