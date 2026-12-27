import base64
from pathlib import Path
import tempfile
import unittest
from unittest import mock

from scripts import copilot_key_check, mac_builder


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

    def test_key_check_passes_only_when_every_other_permission_is_refused(self):
        def run(allowed=None, status=403):
            def call(key, method, path, body=None):
                if path == "/user":
                    return 200, {}, {}
                if path.startswith("/user/repos"):
                    return 200, {}, [] if "private" in path else [{"full_name": "o/r"}]
                return (status if path == allowed else 403), {}, None
            env = {"COPILOT_GITHUB_TOKEN": "github_pat_x", "GH_REPO": "o/app"}
            with mock.patch.object(copilot_key_check, "call", call), mock.patch.dict("os.environ", env), mock.patch("builtins.print"):
                copilot_key_check.main()
        run()
        for allowed, status in (("/gists", 422), ("/repos/o/r/issues", 404), ("/repos/o/app/actions/secrets", 200)):
            with self.assertRaises(SystemExit):
                run(allowed, status)


if __name__ == "__main__":
    unittest.main()
