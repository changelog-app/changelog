"""Screenshot names no set file (scripts/screenshot-sets/*.json) lists. Runs on Linux, before any iPhone job.

python3 -m scripts.factory.shots NAME...  prints each missing name. Advice only (feed-timer captures aren't listed).
"""

import re
import sys

from scripts.ci_paths import registry


def unknown(stems):
    named = {name for own in registry().values() for name in own.get("light", []) + own.get("dark", [])}
    # A longer page N of a named page 1 ships too (scripts/ci-ios.sh extract).
    return [s for s in stems if s not in named and re.sub(r"-[2-8]$", "-1", s) not in named]


if __name__ == "__main__":
    print("\n".join(f"In no set file: {stem}" for stem in unknown(sys.argv[1:])) or "All names known.")
