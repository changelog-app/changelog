"""Narrow writer identity used only for smoke recovery pull requests."""

import re


WRITER = "changelog-factory[bot]"
# GitHub commit f4f52b848963074eb0c2c5fec07e0ac6ff26ca63, REST author.id (not the App ID).
WRITER_ID = 368122559
LABELS = {"factory:unblocker", "factory:revert"}


def writer(user):
    return (user.get("id"), user.get("login"), user.get("type")) == (WRITER_ID, WRITER, "Bot")


def recovery_pull(pr):
    return (writer(pr["user"]) and
            re.fullmatch(r"fix/smoke-revert-[1-9][0-9]*", pr["head"]["ref"]) is not None and
            LABELS <= {label["name"] for label in pr["labels"]})
