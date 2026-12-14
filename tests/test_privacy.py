import unittest

from scripts.factory import privacy


class PrivacyTests(unittest.TestCase):
    def test_terms_match_with_normalization_and_separator_variants(self):
        self.assertTrue(privacy.denylisted("ＦＯＯ", "foo"))
        for value in ("bb-term", "bb_term", "bb term", "BB   TERM"):
            with self.subTest(value=value):
                self.assertTrue(privacy.denylisted(value, "bb-term"))

    def test_word_boundaries_and_routine_text_do_not_match(self):
        for value in ("abb-term", "bb-terminal", "prefixprivateword", "privatewordsuffix", "routine update"):
            with self.subTest(value=value):
                self.assertFalse(privacy.denylisted(value, "bb term\nprivateword"))

    def test_missing_denylist_fails_closed(self):
        for denylist in ("\n", "---"):
            with self.subTest(denylist=denylist), self.assertRaises(ValueError):
                privacy.denylisted("safe", denylist)


if __name__ == "__main__":
    unittest.main()
