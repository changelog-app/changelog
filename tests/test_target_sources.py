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


class AppearanceTests(unittest.TestCase):
    def test_the_app_follows_the_phones_appearance(self):
        # No PR round launches in the phone's dark mode: `shoot` switches the app itself, which would hide a fixed style.
        configs = sorted((ROOT / "Config").glob("*.xcconfig"))
        self.assertTrue(configs)
        for path in (ROOT / "App/Info.plist", ROOT / "project.yml", *configs):
            self.assertNotIn("UIUserInterfaceStyle", path.read_text(encoding="utf-8"), path.name)


class DebugHookTests(unittest.TestCase):
    HOOK = re.compile(r'\bnotify_(?:register|post)|\bQA[A-Z]\w*|"[^"]*\bqa[A-Z-]|--fake-')

    def shipped(self, text):
        """Lines with a QA hook that a release build compiles: outside every `#if DEBUG`."""
        inside, found = [], []
        for line in text.splitlines():
            word, _, condition = line.strip().partition(" ")
            if word == "#if":
                inside.append(condition)
            elif word in ("#elseif", "#else"):
                inside[-1] = condition
            elif word == "#endif":
                inside.pop()
            elif self.HOOK.search(line) and not any(re.fullmatch(r"DEBUG(?: && .+)?", c) and "||" not in c for c in inside):
                found.append(line.strip())
        return found

    def test_no_qa_hook_ships(self):
        for folder in ("App", "Shared", "Widgets", "Packages/Core/Sources"):
            for path in sorted((ROOT / folder).rglob("*.swift")):
                self.assertEqual(self.shipped(path.read_text(encoding="utf-8")), [], f"{path.relative_to(ROOT)}: put it in #if DEBUG")

    def test_finds_a_hook_a_release_build_compiles(self):
        hook = (ROOT / "App/QAAppearance.swift").read_text(encoding="utf-8")
        self.assertEqual(self.shipped(hook), [])
        for condition in ("os(iOS)", "!DEBUG", "DEBUG || os(iOS)"):
            self.assertTrue(self.shipped(hook.replace("DEBUG && targetEnvironment(simulator)", condition, 1)), condition)
        self.assertTrue(self.shipped("#if DEBUG\n#else\nnotify_register_dispatch()\n#endif"))


class WidgetMotionTests(unittest.TestCase):
    """#990: on an Always-On display a change that iOS animates stays blurred. Each face turns that off in one call."""
    TIMELINE = re.compile(r"\b(?:Static|AppIntent|Intent)Configuration\s*\(")
    LIVE = re.compile(r"\bcard\(expanded: \w+\)|\btimer\.(?:compactLeading|compactTrailing|minimal)\b")

    def missing(self, sources):
        """What is wrong in {file name: Swift text}, [] if every face is still."""
        found = []
        for name, text in sources.items():
            widgets, calls = len(self.TIMELINE.findall(text)), len(re.findall(r"\.widgetSurface\(", text))
            if calls < widgets:
                found.append(f"{name}: {widgets} timeline widgets, {calls} .widgetSurface(…, entry: entry)")
            if re.search(r"\.containerBackground\(", text):
                found.append(f"{name}: .widgetSurface sets the container background")
            if "ActivityConfiguration(" in text:
                found += [f"{name}: {view[0]} without .unanimated(on:)" for view in self.LIVE.finditer(text)
                          if not re.match(r"\s*\.unanimated\(on: ", text[view.end():])]
        return found

    def widgets(self):
        return {p.name: p.read_text(encoding="utf-8") for p in sorted((ROOT / "Widgets").rglob("*.swift"))}

    def test_every_widget_changes_at_once(self):
        sources = self.widgets()
        self.assertEqual(self.missing(sources), [])
        self.assertEqual(sum(len(self.TIMELINE.findall(t)) for t in sources.values()), 3)
        self.assertEqual(len(self.LIVE.findall(sources["FeedTimerLiveActivity.swift"])), 5)

    def test_finds_a_widget_without_the_call(self):
        good = "StaticConfiguration(kind: kind, provider: provider) { Face($0).widgetSurface(.clear, entry: $0) }\n"
        self.assertEqual(self.missing({"A.swift": good}), [])
        self.assertTrue(self.missing({"A.swift": good + "StaticConfiguration(kind: other, provider: provider) { Face($0) }\n"}))
        self.assertTrue(self.missing({"A.swift": good + "Face().containerBackground(.clear, for: .widget)\n"}))
        timer = self.widgets()["FeedTimerLiveActivity.swift"]
        for view in ("timer.minimal", "timer.card(expanded: true)"):
            self.assertTrue(self.missing({"T.swift": timer.replace(f"{view}.unanimated(on: timer.shown)", view)}), view)


if __name__ == "__main__":
    unittest.main()
