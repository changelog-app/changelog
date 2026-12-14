"""Private-term matching. Callers never print what matched."""

import re
import unicodedata


def _normalize(value: str) -> str:
    return unicodedata.normalize("NFKC", value).casefold()


def _term_pattern(term: str) -> re.Pattern[str]:
    parts = re.split(r"[-_\s]+", term.strip("-_ \t\r\n"))
    if not all(parts):
        raise ValueError("Privacy check configuration is unavailable.")
    joined = r"[-_\s]+".join(re.escape(part) for part in parts)
    return re.compile(r"(?<![^\W_])" + joined + r"(?![^\W_])")


def denylisted(content: str, denylist: str) -> bool:
    """True when any private term appears. Heuristics stay out: they would revert routine merges."""
    terms = [_term_pattern(_normalize(term.strip())) for term in denylist.splitlines() if term.strip()]
    if not terms:
        raise ValueError("Privacy check configuration is unavailable.")
    text = _normalize(content)
    return any(term.search(text) for term in terms)
