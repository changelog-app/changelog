"""Human factory owner. Repository and bot identities are separate."""

import os
import re


DEFAULT_LOGIN = "kivarsha"
DEFAULT_ID = 49215128
LOGIN_PATTERN = r"[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,37}[a-zA-Z0-9])?"


def owner_login():
    login = os.environ.get("FACTORY_OWNER_LOGIN") or DEFAULT_LOGIN
    if not re.fullmatch(LOGIN_PATTERN, login):
        raise ValueError("Invalid factory owner login")
    return login.lower()


def is_owner(user):
    login = user.get("login")
    return isinstance(login, str) and login.casefold() == owner_login()


def legacy_owner_logins():
    return {owner_login(), DEFAULT_LOGIN}


def owner_id(lookup):
    login = owner_login()
    if login == DEFAULT_LOGIN:
        return DEFAULT_ID
    user = lookup(login)
    if (user.get("type") != "User" or not is_owner(user)
            or type(user.get("id")) is not int or user["id"] < 1):
        raise ValueError("Invalid factory owner identity")
    return user["id"]
