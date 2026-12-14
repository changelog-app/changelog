"""Privacy matching primitives for authenticated events.

This module does not fetch events, publish checks, or take remediation actions.
Callers must obtain the allowlist from a trusted source and never run PR code.
"""

import re
import unicodedata
from collections.abc import Callable, Iterable


_EMAIL = re.compile(r"(?<![\w.+-])[\w.+-]+@[\w-]+(?:\.[\w-]+)+(?![\w-])")
_PHONE = re.compile(r"(?<!\d)(?:\+?1[\s.-]?)?(?:\(\d{3}\)|\d{3})[\s.-]?\d{3}[\s.-]?\d{4}(?!\d)")


def _normalize(value: str) -> str:
    return unicodedata.normalize("NFKC", value).casefold()


def _term_pattern(term: str) -> re.Pattern[str]:
    parts = re.split(r"[-_\s]+", term.strip("-_ \t\r\n"))
    if not all(parts):
        raise ValueError("Privacy check configuration is unavailable.")
    joined = r"[-_\s]+".join(re.escape(part) for part in parts)
    return re.compile(r"(?<![^\W_])" + joined + r"(?![^\W_])")


def check_authorized(
    author: str,
    allowed_authors: Iterable[str],
    content: Callable[[], str],
    denylist: Callable[[], str],
) -> str:
    """Return ignored, passed, or the same failure for every privacy match."""
    allowed = {_normalize(login) for login in allowed_authors}
    if not allowed or "" in allowed:
        raise ValueError("Privacy check configuration is unavailable.")
    if not author or _normalize(author) not in allowed:
        return "ignored"

    return "passed" if passes(content(), denylist()) else "privacy check failed"


def denylisted(content: str, denylist: str) -> bool:
    """True when any private term appears. Heuristics stay out: they would revert routine merges."""
    terms = [_term_pattern(_normalize(term.strip())) for term in denylist.splitlines() if term.strip()]
    if not terms:
        raise ValueError("Privacy check configuration is unavailable.")
    text = _normalize(content)
    return any(term.search(text) for term in terms)


def passes(content: str, denylist: str) -> bool:
    """Scan only after the caller has independently authorized the source."""
    terms = [_term_pattern(_normalize(term.strip())) for term in denylist.splitlines() if term.strip()]
    if not terms:
        raise ValueError("Privacy check configuration is unavailable.")

    text = _normalize(content)
    return not (_EMAIL.search(text) or _PHONE.search(text) or any(term.search(text) for term in terms))
