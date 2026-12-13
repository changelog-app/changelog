"""Content-free diagnostic vocabulary shared by the trusted issuer and its readers."""

from types import MappingProxyType


INVARIANTS = "factory/invariants"
PRIVACY = "factory/privacy"
SCOPE = "factory/plan-scope"
REVIEW = "factory/review"
PASS = "pass"

_COMMON = frozenset({
    "tree_incomplete", "change_count", "change_unsupported", "blob_invalid",
    "rate_limited", "evaluation_incomplete", "policy_halted",
})
CHECK_REASONS = MappingProxyType({
    INVARIANTS: _COMMON | {"env_unverified", "policy_invariants"},
    PRIVACY: _COMMON | {"policy_privacy", "policy_privacy_unavailable"},
    SCOPE: _COMMON | {"plan_missing", "plan_unverified", "policy_scope"},
    REVIEW: _COMMON,
})
REASON_CODES = frozenset().union(*CHECK_REASONS.values())
