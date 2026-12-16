"""#291: Copilot (Linux, no iOS build) split App/QuickLogStore.swift into QuickLogStore+Commit.swift for SwiftLint.
The app compiled it from `App`, but CoreAppTests lists App files one by one, so `commit` was missing there and
ci-ios went red twice. A `Stem+Part.swift` beside an explicitly listed `Stem.swift` must be in the same target."""

from pathlib import Path
import re
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


def sources(project):
    """{target: (explicit .swift files, folder sources)} from project.yml's `targets:` block."""
    found, target, listing, inside = {}, None, False, False
    for line in project.splitlines():
        if re.match(r"\S", line):
            inside, target = line == "targets:", None
        elif not inside:
            continue
        elif (m := re.fullmatch(r"  ([A-Za-z][\w-]*):", line)):
            target, listing = m[1], False
            found[target] = ([], [])
        elif target and line == "    sources:":
            listing = True
        elif target and re.match(r"    \S", line):
            listing = False
        elif listing and (m := re.fullmatch(r"      - (?:path: )?(\S+)", line)):
            found[target][0 if m[1].endswith(".swift") else 1].append(m[1].rstrip("/"))
    return found


def missing(root):
    """(target, split file, listed stem) for every split file its explicit-list target does not compile."""
    out = []
    for target, (files, dirs) in sources((root / "project.yml").read_text()).items():
        for listed in files:
            stem = root / listed
            for split in sorted(stem.parent.glob(stem.stem + "+*.swift")):
                path = split.relative_to(root).as_posix()
                if path not in files and not any(path.startswith(d + "/") for d in dirs):
                    out.append((target, path, listed))
    return out


class TargetSourcesTests(unittest.TestCase):
    def test_split_files_are_listed_with_their_stem(self):
        self.assertEqual(missing(ROOT), [], "\n".join(
            f"project.yml target {t} lists {stem} but not {path}: add `- {path}` under {t} sources."
            for t, path, stem in missing(ROOT)))

    def test_catches_the_291_split(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "App").mkdir()
            for name in ("QuickLogStore.swift", "QuickLogStore+Commit.swift", "QuickLogStoreView.swift"):
                (root / "App" / name).write_text("extension QuickLogStore {}\n")
            project = ("targets:\n  Changelog:\n    sources:\n      - App\n  CoreAppTests:\n    type: bundle.unit-test\n"
                       "    sources:\n      - App/QuickLogStore.swift\n      - AppTests\n    dependencies:\n")
            (root / "project.yml").write_text(project)
            self.assertEqual(missing(root), [("CoreAppTests", "App/QuickLogStore+Commit.swift", "App/QuickLogStore.swift")])
            (root / "project.yml").write_text(project.replace("      - AppTests\n",
                                                              "      - App/QuickLogStore+Commit.swift\n      - AppTests\n"))
            self.assertEqual(missing(root), [])


if __name__ == "__main__":
    unittest.main()
