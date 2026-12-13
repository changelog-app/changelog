"""Serialized merge controller's durable warn-to-block state. No PR text or code."""

import json
import re


ISSUE = 161
RECEIPT = 7681966839
CHOICE = "<!-- factory-answer:v1:7681900192:7681957931:reaction:503529326:A -->"
PREFIX = "factory:trusted-state-"
HEADER = "<!-- factory-trusted-rollout:v1 -->\n"
BOT = 41898282


def initial():
    return {"credited": [], "failed": {}, "streak": 0}


def encode(state):
    return HEADER + json.dumps(state, separators=(",", ":"), sort_keys=True)


def decode(body):
    if not isinstance(body, str) or not body.startswith(HEADER) or len(body) > 64000:
        raise ValueError("Invalid rollout state")
    state = json.loads(body[len(HEADER):])
    if state == "block":
        return state
    if not isinstance(state, dict) or set(state) != {"credited", "failed", "streak"}:
        raise ValueError("Invalid rollout state")
    credited, failed, streak = state["credited"], state["failed"], state["streak"]
    if (type(credited) is not list or any(type(n) is not int or n <= 0 for n in credited)
            or credited != sorted(set(credited)) or type(streak) is not int or not 0 <= streak <= min(2, len(credited))
            or type(failed) is not dict or not all(re.fullmatch(r"[1-9][0-9]*", n) and
                type(sha) is str and re.fullmatch(r"[0-9a-f]{80}", sha) for n, sha in failed.items())
            or body != encode(state)):
        raise ValueError("Invalid rollout state")
    return state


def observe(state, n, base, head, passed):
    if state == "block":
        return state
    credited, failed, streak = set(state["credited"]), state["failed"].copy(), state["streak"]
    key = str(n)
    if passed:
        failed.pop(key, None)
        if n not in credited:
            credited.add(n)
            streak += 1
            if streak == 3:
                return "block"
    elif failed.get(key) != base + head:
        failed[key] = base + head
        streak = 0
    return {"credited": sorted(credited), "failed": failed, "streak": streak}


class Store:
    def __init__(self, repo, api, gh):
        self.repo, self.api, self.gh = repo, api, gh
        self.path = f"issues/{ISSUE}"
        self.anchor = self.find_anchor()
        if self.anchor is None:
            # First install only: distinguish an approved fresh ledger from missing history.
            receipt = api(f"issues/comments/{RECEIPT}", issue=True)
            if (receipt["id"] != RECEIPT or receipt["issue_url"].split("/repos/")[-1] != f"{repo}/{self.path}"
                    or receipt["user"]["id"] != BOT or receipt["created_at"] != receipt["updated_at"]
                    or receipt["body"].splitlines()[-1:] != [CHOICE]):
                raise ValueError("Cannot verify rollout decision")
        self.state = self.read() if self.anchor else initial()

    def find_anchor(self):
        anchors = []
        for event in self.api(f"{self.path}/events?per_page=100", pages=True, issue=True):
            if event["event"] not in {"labeled", "unlabeled"}:
                continue
            label = event["label"]["name"]
            if label.lower().startswith(PREFIX):
                node = label[len(PREFIX):]
                if (event["event"] != "labeled" or event["actor"]["id"] != BOT
                        or not re.fullmatch(r"IC_[a-zA-Z0-9_-]{1,28}", node)):
                    raise ValueError("Invalid rollout anchor")
                anchors.append(node)
        if len(anchors) > 1:
            raise ValueError("Ambiguous rollout anchor")
        return next(iter(anchors), None)

    def read(self):
        actor = "__typename ... on Bot { databaseId }"
        query = ("query($id:ID!){node(id:$id){... on IssueComment{databaseId body lastEditedAt "
                 "repository{nameWithOwner} issue{number} author{" + actor + "} editor{" + actor + "}}}}")
        result = json.loads(self.gh("api", "graphql", "-f", "query=" + query, "-f", "id=" + self.anchor, issue=True))
        comment = result["data"]["node"]
        bot = {"__typename": "Bot", "databaseId": BOT}
        if (result.get("errors") or comment["repository"]["nameWithOwner"] != self.repo
                or comment["issue"]["number"] != ISSUE or comment["author"] != bot
                or (comment["lastEditedAt"] or comment["editor"]) and comment["editor"] != bot
                or type(comment["databaseId"]) is not int or comment["databaseId"] <= 0):
            raise ValueError("Unverified rollout record")
        self.comment = comment["databaseId"]
        return decode(comment["body"])

    def write(self, route, method, *fields):
        return json.loads(self.gh("api", "--method", method, f"repos/{self.repo}/{route}", *fields, issue=True))

    def initialize(self):
        row = self.write(f"{self.path}/comments", "POST", "-f", "body=" + encode(initial()))
        node = row["node_id"]
        if row["user"]["id"] != BOT or not re.fullmatch(r"IC_[a-zA-Z0-9_-]{1,28}", node):
            raise ValueError("Cannot anchor rollout record")
        label = PREFIX + node
        self.write("labels", "POST", "-f", "name=" + label, "-f", "color=ededed")
        self.write(f"{self.path}/labels", "POST", "-f", "labels[]=" + label)
        if self.find_anchor() != node:
            raise ValueError("Rollout anchor write not verified")
        self.anchor = node

    def record(self, n, base, head, passed, real):
        if self.anchor is None:
            self.initialize()
        if self.read() != self.state:
            raise ValueError("Rollout state changed")
        updated = observe(self.state, n, base, head, passed) if real else self.state
        if updated != self.state:
            body = encode(updated)
            decode(body)
            self.write(f"issues/comments/{self.comment}", "PATCH", "-f", "body=" + body)
            if self.read() != updated:
                raise ValueError("Rollout state write not verified")
            self.state = updated
        return self.mode

    @property
    def mode(self):
        return "block" if self.state == "block" else "warn"
