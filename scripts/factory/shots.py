"""Screenshot names the extraction fixtures (tests/test_ci_ios.py) don't know. Runs on Linux, before any iPhone job.

python3 -m scripts.factory.shots NAME...  prints each missing name. Advice only: the fixtures can be incomplete
(feed-timer captures aren't listed).
"""

import re
import sys


def unknown(stems):
    from tests.test_ci_ios import QuickLogScreenshotExportTests as fixtures

    # Extraction takes pages 1 to 8 of these three screens (scripts/ci-ios.sh).
    page = re.compile(r"((?:quick-log|timeline|growth)-.+)-[1-8]")
    return [s for s in stems if s not in fixtures.shots
            and not ((m := page.fullmatch(s)) and f"{m[1]}-1" in fixtures.shots)]


if __name__ == "__main__":
    print("\n".join(f"No extraction fixture: {stem}" for stem in unknown(sys.argv[1:])) or "All names known.")
