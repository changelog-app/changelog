"""Human factory owner. Repository and bot identities are separate."""

import os
import re


DEFAULT_LOGIN = "kivarsha"
DEFAULT_ID = 49215128
APP_ID = 368122559  # changelog-factory[bot]
LOGIN_PATTERN = r"[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,37}[a-zA-Z0-9])?"


def owner_login():
    login = os.environ.get("FACTORY_OWNER_LOGIN") or DEFAULT_LOGIN
    if not re.fullmatch(LOGIN_PATTERN, login):
        raise ValueError("Invalid factory owner login")
    return login.lower()


def is_owner(user):
    login = user.get("login")
    return isinstance(login, str) and login.casefold() == owner_login()


def author(pull):
    """Whose pull request this is. One the factory App opened from a Mac builder branch is his who started that run: the
    workflow starts for this account only (ADR 0026). Same rules as for one he opened himself."""
    head = pull["head"]
    if (pull["user"].get("id") == APP_ID and (head["ref"] or "").startswith("mac-builder/")
            and (head["repo"] or {}).get("full_name") == pull["base"]["repo"]["full_name"]):
        return {"type": "User", "login": DEFAULT_LOGIN, "id": DEFAULT_ID}
    return pull["user"]


def answer_text(body):
    """An owner comment without the one suffix the coordinator adds when it posts his chat answer for him (owner
    2026-12-24). Any other extra text still makes it conversation, not an answer."""
    return (body or "").strip().removesuffix(" (from chat)")


def owner_id(lookup):
    login = owner_login()
    if login == DEFAULT_LOGIN:
        return DEFAULT_ID
    user = lookup(login)
    if (user.get("type") != "User" or not is_owner(user)
            or type(user.get("id")) is not int or user["id"] < 1):
        raise ValueError("Invalid factory owner identity")
    return user["id"]
