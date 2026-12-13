"""Interpret owner reactions to a verified decision brief."""

from datetime import datetime
from .owner_identity import is_owner


REACTIONS = {
    "+1": "recommendation",
    "rocket": "A",
    "hooray": "B",
    "heart": "C",
    "-1": "hold",
    "confused": "question",
}


def candidates(reactions, brief_time, option_count):
    """Yield recognized owner reactions with verified IDs and UTC-aware timestamps."""
    for reaction in reactions:
        if not isinstance(reaction, dict) or not isinstance(reaction.get("user"), dict):
            raise ValueError("invalid reaction")
        if not is_owner(reaction["user"]):
            continue
        content = reaction.get("content")
        if content not in REACTIONS:
            continue
        value = reaction.get("created_at")
        if not isinstance(value, str):
            raise ValueError("invalid reaction timestamp")
        when = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if when.tzinfo is None:
            raise ValueError("invalid reaction timestamp")
        if when < brief_time:
            continue
        choice = REACTIONS[content]
        if choice in ("A", "B", "C") and "ABC".index(choice) >= option_count:
            choice = "invalid"
        reaction_id = reaction.get("id")
        if type(reaction_id) is not int or reaction_id <= 0:
            raise ValueError("invalid reaction id")
        yield when, reaction_id, choice, content


def select(reactions, brief_time, option_count):
    """Return the latest owner choice, or ambiguous when timestamps tie."""
    events = list(candidates(reactions, brief_time, option_count))
    if not events:
        return None
    latest = max(candidate[0] for candidate in events)
    matches = [candidate for candidate in events if candidate[0] == latest]
    if len(matches) != 1:
        return ("ambiguous", None, None)
    _, reaction_id, choice, content = matches[0]
    return (choice, reaction_id, content)
