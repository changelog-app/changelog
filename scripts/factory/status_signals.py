"""Describe merge-group checks separately from PR-head admission."""

CI = "Merge groups require ci-core and ci-ios. The controller checks the four trusted results before enqueue."
CHECK_SETUP = "Main's required checks differ from ci-core and ci-ios. Review the ruleset."
UNKNOWN = "Could not verify main's required checks. Trusted checks remain a PR admission requirement."


def setup(rules):
    contexts = {c["context"] for rule in rules if rule["type"] == "required_status_checks"
                for c in rule["parameters"]["required_status_checks"]}
    return CI if contexts == {"ci-core", "ci-ios"} else CHECK_SETUP
