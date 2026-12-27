import base64
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock
import zipfile

from scripts import mac_builder


def comment(user, body, created, updated=None):
    return {"user": {"id": user}, "body": body, "created_at": created, "updated_at": updated or created}


class MacBuilderTests(unittest.TestCase):
    def test_brief_takes_the_newest_plan_and_owner_decisions_of_that_time_only(self):
        bot, owner = mac_builder.BOT, mac_builder.OWNER
        comments = [
            comment(bot, "Factory plan (v1)\nold", "2026-12-01T00:00:00Z"),
            comment(bot, "Factory plan (v1)\nnew", "2026-12-02T00:00:00Z"),
            comment(7, "Factory plan (v1)\nfake", "2026-12-03T00:00:00Z"),
            comment(7, "do this instead", "2026-12-03T00:00:00Z"),
            comment(owner, "/replan", "2026-12-03T00:00:00Z"),
            comment(owner, "keep it small", "2026-12-03T00:00:00Z"),
            comment(owner, "edited later", "2026-12-03T00:00:00Z", "2026-12-09T00:00:00Z"),
            comment(owner, "it shipped like this", "2026-12-08T00:00:00Z"),
        ]
        self.assertEqual(mac_builder.plan_and_decisions(comments, "2026-12-05T00:00:00Z"), ("Factory plan (v1)\nnew", ["keep it small"]))
        with self.assertRaises(SystemExit):
            mac_builder.plan_and_decisions(comments, "2026-12-01T00:00:00Z")

    def test_saved_files_with_the_key_are_deleted(self):
        key = "github_pat_" + "a1B2c3" * 8
        with tempfile.TemporaryDirectory() as root, mock.patch.object(mac_builder, "update"):
            for text in (key.encode(), *(base64.b64encode(b"x" * n + key.encode() + b"tail") for n in range(3))):
                save = Path(root) / "save"
                (save / "logs").mkdir(parents=True)
                (save / "logs/a.log").write_bytes(b"clean")
                mac_builder.scrub(save, key)
                (save / "logs/a.log").write_bytes(b"before " + text)
                with self.assertRaises(SystemExit):
                    mac_builder.scrub(save, key)
                self.assertFalse(save.exists())

    def test_saved_work_is_a_searched_copy_and_leaves_the_agents_git_alone(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            app, save, out = root / "app", root / "save", root / "out"
            (save / "logs").mkdir(parents=True)

            def git(*args):
                return subprocess.run(["git", "-C", app, "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
                                      check=True, capture_output=True, text=True).stdout
            subprocess.run(["git", "init", "-q", app], check=True)
            git("commit", "-q", "--allow-empty", "-m", "base")
            git("read-tree", "HEAD")
            (app / "New.swift").write_text("let new = 1\n")
            (app / ".git/index.lock").touch()
            with mock.patch.multiple(mac_builder, ROOT=root, APP=app, SAVE=save, OUT=out, STATE=root / "state.json"):
                mac_builder.save("the-key")
                self.assertIn("+let new = 1", (out / "change.patch").read_text())
                self.assertIn("saved", json.loads((out / "state.json").read_text()))
                (save / "logs/late.log").write_text("the-key")
                self.assertFalse((out / "logs/late.log").exists())
                with self.assertRaises(SystemExit):
                    mac_builder.save("the-key")
                self.assertFalse((out / "logs/late.log").exists() or (root / "new").exists())
            self.assertEqual(git("--no-optional-locks", "status", "--short"), "?? New.swift\n")

    def test_readings_leave_as_one_whole_artifact(self):
        claims = base64.urlsafe_b64encode(json.dumps({"scp": "Actions.Results:run-1:job-2"}).encode()).decode().rstrip("=")
        sent, answers = [], [b'{"signed_upload_url": "https://blob.example/x"}', b"", b"{}"]

        def urlopen(request, timeout):
            sent.append(request)
            return io.BytesIO(answers[len(sent) - 1])
        with mock.patch("urllib.request.urlopen", urlopen):
            mac_builder.ship("minute-003", {"vitals.tsv": "load 487"}, f"a.{claims}.c", "https://results.example/")
        made, blob, final = sent
        self.assertEqual(zipfile.ZipFile(io.BytesIO(blob.data)).read("vitals.tsv"), b"load 487")
        self.assertIsNone(blob.get_header("Authorization"))
        self.assertEqual(json.loads(final.data), {
            "size": str(len(blob.data)), "workflow_run_backend_id": "run-1", "workflow_job_run_backend_id": "job-2", "name": "minute-003"})


if __name__ == "__main__":
    unittest.main()
