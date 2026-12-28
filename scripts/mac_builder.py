"""Mac builder pilot (owner 2026-12-26, ADR 0026): one Copilot agent builds a planned idea on a free GitHub Mac.

Workflow steps (.github/workflows/mac-builder.yml), run from main's copy:
  brief    stops when current work changes the same app files; then issue, published plan and owner decisions, nobody else's
           text (read-only GitHub token)
  watch    all job long: load, memory and the busiest processes, one artifact a minute, since a lost Mac loses its log
  prepare  the base commit without history or remote, a first build, then github.com blocked
  warmup   unit tests and one short UI test: does this Mac survive its simulator? Before any credits
  slice    30 minutes of the agent. Every 10 minutes and at the end its work goes to out/, searched for the key: `watch`
           sends the patch and notes from there, the upload step everything
  finish   job summary; `done=true` only when the agent proved its change
  push     Linux: privacy and secret scans, then a branch
Agent commands (`builder ...`): build, unit, ui, round, lint, wait, done, stuck.
One of them runs at a time and outlives a slice. A build never shares the Mac with a running simulator. Only the normal
iPhone job's scripts/ci-ios.sh starts one: a Mac with its own way of testing went silent at load 500 (run 52067742840).
"""

import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.request
import uuid
import zipfile

OWNER, BOT = 49215128, 41898282
MODEL, CLI, CREDITS = "claude-opus-5.6", "1.0.129", 3000
SLICE, RUN, SAVE_EVERY = 30 * 60, 165 * 60, 10 * 60
BLOCKED = ("github.com", "www.github.com", "raw.githubusercontent.com", "codeload.github.com", "gist.github.com")
DENIED = ("sudo", "curl", "wget", "gh", "ps", "xcodebuild", "npm", "npx", "pip", "pip3", "brew", "git fetch", "git pull",
          "git clone", "git push", "git remote", "git commit", "git ls-remote")
TOOLS = "bash,read_bash,stop_bash,list_bash,view,create,edit,grep,glob,skill"
SHA = re.compile(r"[0-9a-f]{40}")
ROOT = Path(os.environ.get("RUNNER_TEMP", "/nonexistent")) / "pilot"
APP, SAVE, OUT, STATE, JOB = ROOT / "app", ROOT / "save", ROOT / "out", ROOT / "state.json", ROOT / "job.json"
DERIVED = ROOT.parent / "derived"
TOOLS_AT = Path("/opt/mac-builder")
LIMITS = {"build": 30, "unit": 30, "ui": 40, "round": 80, "lint": 10}


def sh(*args, check=True, quiet=False, **options):
    out = subprocess.DEVNULL if quiet else None
    return subprocess.run([str(a) for a in args], check=check, stdout=options.pop("stdout", out), **options)


def read(*args, **options):
    return subprocess.run([str(a) for a in args], check=True, capture_output=True, text=True, **options).stdout


def load(path=None):
    path = path or STATE
    return json.loads(path.read_text()) if path.exists() else {}


def update(**values):
    ROOT.mkdir(parents=True, exist_ok=True)
    state = load() | values
    STATE.with_suffix(".new").write_text(json.dumps(state))
    STATE.with_suffix(".new").replace(STATE)
    return state


# What the agent may read.

def plan_and_decisions(comments, until):
    """The newest published plan and the owner's own comments after it, all before `until`. An edit after `until` counts
    as unknown. Older comments went into that plan."""
    seen = [c for c in comments if max(c["created_at"], c["updated_at"]) < until]
    plan = [c for c in seen if c["user"]["id"] == BOT and c["body"].startswith("Factory plan (v1)")]
    if not plan:
        raise SystemExit("No published plan before that time.")
    return plan[-1]["body"], [c["body"] for c in seen if c["user"]["id"] == OWNER and not c["body"].startswith("/")
                              and c["created_at"] > plan[-1]["created_at"]]


def brief():
    repo, issue, base = os.environ["GH_REPO"], int(os.environ["ISSUE"]), os.environ["BASE"]
    until, resume = os.environ.get("UNTIL") or "9999", os.environ.get("RESUME", "")
    if not SHA.fullmatch(base) or not re.fullmatch(r"9999|\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", until):
        raise SystemExit("Need a full base SHA, and `until` like 2026-12-26T18:49:54Z.")

    def api(path):
        return json.loads(read("gh", "api", f"repos/{repo}/{path}"))

    if api(f"compare/main...{base}")["status"] not in ("behind", "identical"):
        raise SystemExit("The base commit is not on main.")
    if resume:
        run = api(f"actions/runs/{int(resume)}")
        if (run["path"], run["head_branch"]) != (".github/workflows/mac-builder.yml", "main"):
            raise SystemExit("`resume` is not a run of this workflow on main.")
    idea = api(f"issues/{issue}")
    if idea["user"]["id"] not in (OWNER, BOT):
        raise SystemExit("The issue's author is not trusted.")
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))  # `-I` leaves the checkout off sys.path.
    from scripts.factory import assignment  # Here: later steps run this file alone, outside the checkout.
    if why := assignment.builder_held(repo, issue, frozenset(json.loads(os.environ["ALLOWED_AUTHORS"]))):
        raise SystemExit(f"::error::Not started, #{issue} waits: {why}. Start it again when that work is merged or closed.")
    pages = json.loads(read("gh", "api", "--paginate", "--slurp", f"repos/{repo}/issues/{issue}/comments?per_page=100"))
    plan, decisions = plan_and_decisions([c for page in pages for c in page], until)
    ROOT.mkdir(parents=True, exist_ok=True)
    (ROOT / "plan.md").write_text(plan)
    (ROOT / "brief.md").write_text("\n\n".join([
        f"# Idea #{issue}: {idea['title']}", idea["body"] or "", "# Approved plan", plan,
        "# Decisions after the plan (they win over it)", *(decisions or ["None."])]) + "\n")
    print(f"Brief: issue #{issue}, its plan, {len(decisions)} decisions.")


# The machine.

def block_github():
    lines = "".join(f"0.0.0.0 {host}\n::1 {host}\n" for host in BLOCKED)
    sh("sudo", "tee", "-a", "/etc/hosts", input=lines.encode(), quiet=True)
    if sys.platform == "darwin":
        sh("sudo", "dscacheutil", "-flushcache")
        sh("sudo", "killall", "-HUP", "mDNSResponder", check=False)
    if not subprocess.run(["git", "ls-remote", "https://github.com/github/docs", "HEAD"], capture_output=True).returncode:
        raise SystemExit("github.com still answers.")


def vitals():
    """[load, available MB, swap MB, busiest processes, biggest processes]. Available = free, inactive, speculative and
    purgeable pages. Processes of one name count together: `Name x3 120%`."""
    text = read("vm_stat", timeout=30)
    size = int(re.search(r"page size of (\d+)", text)[1])
    pages = {k: int(v) for k, v in re.findall(r"Pages ([a-z]+): +(\d+)", text)}
    free = sum(pages.get(k, 0) for k in ("free", "inactive", "speculative", "purgeable")) * size >> 20
    swap = re.search(r"used = ([\d.]+)M", read("sysctl", "-n", "vm.swapusage", timeout=30))
    names = {}
    for line in read("ps", "-Aceo", "pcpu,rss,comm", timeout=30).splitlines()[1:]:
        cpu, rss, name = line.split(None, 2)
        count, busy, big = names.get(name.strip(), (0, 0, 0))
        names[name.strip()] = count + 1, busy + float(cpu.replace(",", ".")), big + (int(rss) >> 10)

    def top(field, unit):
        most = sorted(names.items(), key=lambda item: item[1][field], reverse=True)[:6]
        return ", ".join(f"{name} x{own[0]} {own[field]:.0f}{unit}" for name, own in most)
    return [round(os.getloadavg()[0]), free, round(float(swap[1])) if swap else 0, top(1, "%"), top(2, " MB")]


def ship(name, files, token, url):
    """One small artifact through the runner's own upload service: run steps have no action for it."""
    claims = token.split(".")[1]
    scope = json.loads(base64.urlsafe_b64decode(claims + "=" * (-len(claims) % 4)))["scp"]
    run, job_ = re.search(r"Actions\.Results:([\w-]+):([\w-]+)", scope).groups()
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w", zipfile.ZIP_DEFLATED) as archive:
        for file, content in files.items():
            archive.writestr(file, content)

    def call(method, **body):
        body |= {"workflow_run_backend_id": run, "workflow_job_run_backend_id": job_, "name": name}
        request = urllib.request.Request(
            f"{url.rstrip('/')}/twirp/github.actions.results.api.v1.ArtifactService/{method}", json.dumps(body).encode(),
            {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
        with urllib.request.urlopen(request, timeout=20) as answer:
            return json.load(answer)
    target = call("CreateArtifact", version=4)["signed_upload_url"]
    blob = {"x-ms-blob-type": "BlockBlob", "Content-Type": "application/zip"}
    urllib.request.urlopen(urllib.request.Request(target, data.getvalue(), blob, method="PUT"), timeout=20).close()
    call("FinalizeArtifact", size=str(len(data.getvalue())))


def watch():
    """The upload token comes through a pipe: never in an environment, a file or a log."""
    access, sent, lines = json.load(sys.stdin), "-", ""
    SAVE.mkdir(parents=True, exist_ok=True)
    for minute in range(185):
        due = time.monotonic() + 60
        try:
            row = vitals()
        except (OSError, ValueError, TypeError, subprocess.SubprocessError) as error:
            row = [round(os.getloadavg()[0]), "", "", type(error).__name__, ""]
        lines += "\t".join(map(str, [time.strftime("%H:%M:%S", time.gmtime()), *row, sent])) + "\n"
        (SAVE / "vitals.tsv").write_text(lines)
        files = {"vitals.tsv": lines}
        try:
            files |= {name: (OUT / name).read_bytes() for name in ("change.patch", "notes.md", "state.json")}
        except OSError:
            pass  # Nothing saved yet, or being replaced: the next minute has it.
        try:
            ship(f"minute-{minute:03d}", files, access["token"], access["url"])
            sent = "sent"
        except Exception as error:  # Whatever it is, the next minute counts more. Its text could hold the signed URL.
            sent = type(error).__name__
        time.sleep(max(0, due - time.monotonic()))


def copilot(prompt, session, usage, *extra):
    denied = [part for name in DENIED for part in ("--deny-tool", f"shell({name})" if " " in name else f"shell({name}:*)")]
    urls = [part for host in (*BLOCKED, "api.github.com") for part in ("--deny-url", host)]
    # The agent has a shell, so the CLI strips the key from every command it starts, and masks it.
    # GITHUB_ENV and the like would reach later steps of this job.
    env = {k: v for k, v in os.environ.items() if k not in ("GITHUB_ENV", "GITHUB_PATH", "GITHUB_OUTPUT", "GITHUB_STEP_SUMMARY")}
    env |= {"COPILOT_HOME": str(ROOT / "home"), "PATH": f"{TOOLS_AT}:{env['PATH']}"}
    return subprocess.Popen(
        ["copilot", "-p", prompt, "--model", MODEL, "--session-id", session, "--available-tools", TOOLS, "--allow-all-tools",
         "--allow-all-paths", *denied, *urls, "--secret-env-vars=COPILOT_GITHUB_TOKEN,GH_TOKEN,GITHUB_TOKEN",
         "--disable-builtin-mcps", "--no-ask-user", "--no-auto-update", "--sync-session=off", "--stream", "off",
         "--max-ai-credits", str(CREDITS), "--usage-output-file", str(usage), *extra], cwd=APP, env=env)


def newest_save(folder):
    """The last saved work of the run to continue, wherever that run's artifacts have it."""
    saved = max(folder.rglob("state.json"), key=lambda path: load(path)["saved"], default=None)
    if not saved:
        raise SystemExit("That run saved nothing. Start without `resume`.")
    if any(load(saved)[name] != load()[name] for name in ("issue", "base")):
        raise SystemExit("`resume` is a run of another issue or base commit.")
    return saved.parent


def prepare():
    update(started=time.time(), base=os.environ["BASE"], issue=os.environ["ISSUE"], builds=0, passed={},
           session=str(uuid.uuid4()))
    main = Path(os.environ["GITHUB_WORKSPACE"])
    shutil.copy(main / ".github/mac-builder/prompt.md", ROOT)
    (ROOT / "builder").write_text(f'#!/bin/bash\nexec python3 -I "{TOOLS_AT}/mac_builder.py" "$@"\n')
    # Root's: later steps run this script with the key, so the agent must not edit it.
    sh("sudo", "mkdir", "-p", TOOLS_AT)
    sh("sudo", "install", "-m", "755", main / "scripts/mac_builder.py", ROOT / "builder", TOOLS_AT)
    # Main may hold the shipped answer of a replay.
    for path in main.iterdir():
        shutil.rmtree(path) if path.is_dir() and not path.is_symlink() else path.unlink()
    APP.mkdir()
    sh("git", "init", "-q", APP)
    sh("git", "-C", APP, "fetch", "-q", "--depth", "1", f"https://github.com/{os.environ['GH_REPO']}", os.environ["BASE"])
    sh("git", "-C", APP, "checkout", "-q", "FETCH_HEAD")
    (APP / ".git/FETCH_HEAD").unlink()
    notes = SAVE / "notes.md"
    if os.environ.get("RESUME"):
        saved = newest_save(ROOT / "resume")
        if (saved / "change.patch").stat().st_size:
            sh("git", "-C", APP, "apply", "--exclude=.github/*", saved / "change.patch")
        shutil.copy(saved / "notes.md", notes)
        print(f"Continues from {saved.name}.")
    else:
        notes.write_text("# Notes\n")
    sh("npm", "install", "--global", "--silent", f"@github/copilot@{CLI}")
    build(first=True)
    block_github()


def scrub(folder, key):
    """The key must never leave in an artifact. Artifacts are public and unmasked."""
    raw = key.encode()
    forms = [raw, *(base64.b64encode(b"x" * pad + raw)[4:-4] for pad in range(3))]
    if any(form in path.read_bytes() for path in folder.rglob("*") if path.is_file() for form in forms):
        shutil.rmtree(folder)
        update(finished="key")
        raise SystemExit("::error::The Copilot key was in the saved files. They were not sent and the run stopped.")


def patch():
    """With an index of its own: the agent may use git at the same moment."""
    index = ROOT / f"index-{os.getpid()}"
    shutil.copy(APP / ".git/index", index)
    env = os.environ | {"GIT_INDEX_FILE": str(index)}
    sh("git", "add", "-AN", cwd=APP, env=env)
    return subprocess.run(["git", "diff", "--binary", "HEAD"], cwd=APP, check=True, capture_output=True, env=env).stdout


def save(key):
    """A frozen copy is searched for the key and sent: a running build still writes to save/."""
    (SAVE / "change.patch").write_bytes(patch())
    (SAVE / "commands.txt").write_text("\n".join(commands()) + "\n")
    (SAVE / "state.json").write_text(json.dumps(load() | {"saved": time.time()}, indent=1))
    new = ROOT / "new"
    shutil.rmtree(new, ignore_errors=True)
    shutil.copytree(SAVE, new)
    scrub(new, key)
    shutil.rmtree(OUT, ignore_errors=True)
    new.rename(OUT)


def commands():
    """What the agent ran, for the audit afterwards. Not the whole session: it repeats the CLI's own instructions."""
    for log in (ROOT / "home/session-state").glob("*/events.jsonl"):
        for line in log.read_text(errors="replace").splitlines():
            try:
                event = json.loads(line)
            except ValueError:  # Being written, or cut off with the agent.
                continue
            if event.get("type") == "tool.execution_start":
                data = event["data"]
                args = data.get("arguments") or {}
                yield f"{event.get('timestamp', '')} {data['toolName']}: {args.get('command') or args.get('path') or args.get('pattern') or args}"


def slice_():
    state = load()
    if state.get("finished"):
        return print(f"Already finished: {state['finished']}.")
    end = min(time.time() + SLICE, state["started"] + RUN)
    usage, turns, key = ROOT / "usage.json", 0, os.environ["COPILOT_GITHUB_TOKEN"]
    while (left := end - time.time()) > 90 and turns < 8 and not load().get("finished"):
        # The last slice or turn left a command running: no credits for waiting.
        if alive(load(JOB)):
            time.sleep(10)
            continue
        first = not (ROOT / "home/session-state").exists()
        prompt = (ROOT / "prompt.md").read_text().replace("$ROOT", str(ROOT)) if first else (
            "Continue the same task from where you stopped. A `builder` command may still run: `builder wait`. "
            "You are finished only after `builder done` or `builder stuck`.")
        agent = copilot(prompt, state["session"], usage)
        turns += 1
        try:
            while agent.poll() is None and (left := end - time.time()) > 0:
                try:
                    agent.wait(timeout=min(left, SAVE_EVERY))
                except subprocess.TimeoutExpired:
                    try:
                        save(key)
                    except (OSError, ValueError, subprocess.SubprocessError) as error:
                        print(f"Not saved this time: {type(error).__name__}", flush=True)
        finally:  # Also when the key was found in the saved files.
            if agent.poll() is None:
                agent.send_signal(signal.SIGINT)
                try:
                    agent.wait(timeout=60)
                except subprocess.TimeoutExpired:
                    agent.kill()
        if usage.exists():
            credits = round(json.loads(usage.read_text())["totalNanoAiu"] / 1e9, 1)
            update(credits=credits)
            print(f"[credits] {credits}", flush=True)
            if credits >= CREDITS:
                update(finished="credits")
    save(key)


def finish():
    state, rows = load(), [r.split("\t") for r in (SAVE / "vitals.tsv").read_text().splitlines()]
    rows = [r for r in rows if r[2]]
    # Edits after `builder done` were never tested.
    done = state.get("finished") == "done" and tree() == state["passed"]["round"]
    text = "\n".join([
        f"### Mac builder: {state.get('finished', 'ran out of time')}", "",
        f"- Start to end: {round((state.get('ended', time.time()) - state['started']) / 60)} min",
        f"- Builds: {state['builds']}", f"- Credits: {state.get('credits', 'unknown')}",
        f"- Lowest available memory: {min((int(r[2]) for r in rows), default=0)} MB, highest swap: {max((int(r[3]) for r in rows), default=0)} MB, "
        f"highest load: {max((int(r[1]) for r in rows), default=0)}",
        f"- {state.get('reason', '')}"])
    print(text)
    for name, line in (("GITHUB_STEP_SUMMARY", text), ("GITHUB_OUTPUT", f"done={str(done).lower()}")):
        with open(os.environ[name], "a") as out:
            print(line, file=out)


# What the agent runs.

def phone():
    """The same phone as scripts/ci-ios.sh, so both use one build."""
    found = []
    for runtime, phones in json.loads(read("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"].items():
        match = re.search(r"SimRuntime\.iOS-([\d-]+)$", runtime)
        version = [int(n) for n in match[1].split("-")] if match else [0]
        found += [(p["name"] == "iPhone 17", version, p["udid"]) for p in phones
                  if version[0] >= 27 and p["name"].startswith("iPhone ")]
    return max(found)[2]


def tree():
    """What was tested. Docs change without a new test; XcodeGen rewrites the project."""
    sh("git", "add", "-AN", cwd=APP)
    return hashlib.sha256(read("git", "diff", "--binary", "HEAD", "--", ".", ":(exclude)docs", ":(exclude)*.md",
                               ":(exclude)Changelog.xcodeproj", cwd=APP).encode()).hexdigest()


def passed(name, mark):
    update(passed=load().get("passed", {}) | {name: mark})


def xcodebuild(*args):
    signing = ("CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-", "CODE_SIGN_STYLE=Manual", "DEVELOPMENT_TEAM=")
    sh("xcodebuild", "-project", "Changelog.xcodeproj", "-scheme", "Changelog", "-onlyUsePackageVersionsFromResolvedFile",
       "-destination", f"platform=iOS Simulator,id={phone()}", "-derivedDataPath", DERIVED, *signing, *args, cwd=APP)


def build(first=False):
    mark = tree()
    if load().get("built") == mark:
        return
    sh("xcrun", "simctl", "shutdown", "all")
    sh("xcodegen", "generate", "--quiet", cwd=APP)
    if not first:
        update(builds=load()["builds"] + 1)
    xcodebuild("-quiet", "build-for-testing")
    update(built=mark)


def iphone(shard, areas, planned=""):
    """One run of the normal iPhone job's script. It builds, then starts the simulator, then tests."""
    temp = ROOT.parent
    for path in [*temp.glob("*.xcresult"), *temp.glob("quick-log-*"), temp / "ci-ios-failure", temp / "failed-tests.jsonl"]:
        shutil.rmtree(path, ignore_errors=True) if path.is_dir() else path.unlink(missing_ok=True)
    sh("xcrun", "simctl", "shutdown", "all")
    sh("xcrun", "simctl", "erase", phone())
    sh("xcodegen", "generate", "--quiet", cwd=APP)
    mark = tree()
    if load().get("built") != mark:
        update(builds=load()["builds"] + 1)
    script = APP / "scripts/ci-ios.sh"
    # Older starting commits only compile without CAPTURE_QUICK_LOG.
    env = os.environ | {"AREAS": areas, "PLANNED": planned, "FAST_FAIL": "false", "CAPTURE_QUICK_LOG": "true"}
    try:
        sh("bash", script, shard, cwd=APP, env=env)
        update(built=mark)
        if areas != "none":
            sh("bash", script, "extract", shard, cwd=APP, env=env)
    finally:
        sh("bash", script, "failures", shard, cwd=APP, env=env, check=False)
        (SAVE / "pictures").mkdir(parents=True, exist_ok=True)
        for shot in [*temp.glob("quick-log-shots/*.png"), *temp.glob("ci-ios-failure/*/*.png")]:
            out = SAVE / "pictures" / (("" if shot.parent.name == "quick-log-shots" else "failure-") + shot.name)
            sh("sips", "-Z", "1100", shot, "--out", out, quiet=True)
            print(f"picture: {out}")
        sh("xcrun", "simctl", "shutdown", "all", check=False)
    return mark


def warmup():
    began = time.time()
    unit()
    print(f"This Mac survived its simulator: {round((time.time() - began) / 60)} min.")


def unit():
    iphone("test", "none")


def ui(area):
    iphone("screens", area)


def touched():
    """What `builder round` tests: the areas the plan names, by a picture or their list, else those of the changed files.
    UI test files don't count then: a helper there reaches every area (#691: 20). The pull request's round runs the rest."""
    rule = runpy.run_path(str(APP / "scripts/ci_paths.py"))
    sh("git", "add", "-AN", cwd=APP)
    plan = (ROOT / "plan.md").read_text()
    named = [f"scripts/screenshot-sets/{name}" for name in rule["registry"]() if f"screenshot-sets/{name}" in plan]
    changed = read("git", "diff", "--name-only", "-z", "--no-renames", "HEAD", cwd=APP).split("\0")[:-1]
    own = [path for path in changed if not path.startswith(rule["UI_TESTS"])]
    areas = rule["areas"]([{"filename": path} for path in named], plan) or rule["areas"]([{"filename": path} for path in own])
    halves = [half for half in rule["shares"](areas) if half != "none"]
    return ",".join(halves) or "none", ",".join(rule["pages"](plan))


def round_():
    areas, planned = touched()
    print(f"areas: {areas}")
    passed("round", iphone("test", areas, planned))


def lint():
    mark = tree()
    sh("xcrun", "swift", "format", "lint", "--strict", "--recursive", "App", "Packages/Core/Sources", "Packages/Core/Tests", cwd=APP)
    sh("swiftlint", "lint", "--strict", "--quiet", cwd=APP)
    # Not QATourManifestTests: it needs a newer bash than macOS has. The pull request's Linux job runs it.
    sh("python3", "-m", "unittest", "tests.test_ci_paths", "tests.test_ci_ios.CIIOSSimulatorTests",
       "tests.test_ci_ios.ScreenshotExportTests", "tests.test_pebble_tokens", "tests.test_target_sources", cwd=APP)
    passed("lint", mark)


def done():
    mark, marks = tree(), load().get("passed", {})
    missing = [name for name in ("round", "lint") if marks.get(name) != mark]
    if not patch():
        missing.append("a change")
    if missing:
        raise SystemExit(f"Not done. Missing for the current code: {', '.join(missing)}.")
    update(finished="done", ended=time.time())
    print("Done. End your turn.")


def stuck(*reason):
    update(finished="stuck", ended=time.time(), reason=" ".join(reason)[:500])
    print("Noted. End your turn.")


def alive(job):
    try:
        os.kill(job["pid"], 0)
        return True
    except (OSError, KeyError):
        return False


def wait():
    job = load(JOB)
    if not job:
        return print("Nothing runs.")
    result = Path(job["log"]).with_suffix(".exit")
    while not result.exists() and alive(job):
        time.sleep(2)
    time.sleep(1)
    lines = Path(job["log"]).read_text(errors="replace").splitlines()
    code = int(result.read_text()) if result.exists() else 137
    marked = [line for line in lines[:-40] if re.search(r"error:|\bfailed\b|Failing tests|^picture:|^areas:", line)]
    print("\n".join([*marked[-60:], *lines[-40:]]))
    left = round((load()["started"] + RUN - time.time()) / 60)
    print(f"`builder {job['name']}`: {'passed' if code == 0 else f'FAILED ({code})'}. {left} min left. Full log: {job['log']}")
    JOB.unlink(missing_ok=True)
    raise SystemExit(code)


def start(name, args):
    if load(JOB):
        raise SystemExit("A builder command still runs or was not read yet: `builder wait`.")
    logs = SAVE / "logs"
    logs.mkdir(parents=True, exist_ok=True)
    log = logs / f"{len(list(logs.glob('*.log'))) + 1:02d}-{name}.log"
    with open(log, "w") as out:
        sh(sys.executable, "-I", __file__, "job", log, name, *args, stdout=out, stderr=out, stdin=subprocess.DEVNULL)
    wait()


def job(log, name, *args):
    """Runs one agent command to its end or its time limit, whatever happens to the agent: its own process tree."""
    if pid := os.fork():
        JOB.write_text(json.dumps({"name": name, "pid": pid, "log": log}))
        os._exit(0)
    os.setsid()
    sys.stdout.reconfigure(line_buffering=True)

    def late(*_):
        print(f"error: stopped after {LIMITS[name]} minutes")
        sys.stdout.flush()
        Path(log).with_suffix(".exit").write_text("124")
        os.killpg(0, signal.SIGKILL)
    signal.signal(signal.SIGALRM, late)
    signal.alarm(LIMITS[name] * 60)
    code = 1
    try:
        WORK[name](*args)
        code = 0
    except subprocess.CalledProcessError as error:
        code = error.returncode if error.returncode > 0 else 1
        print(f"error: {' '.join(error.cmd[:3])} ended with {error.returncode}")
    except SystemExit as error:
        print(error)
    finally:
        sys.stdout.flush()
        Path(log).with_suffix(".exit").write_text(str(code))


# Linux, with the write token. Only main's code runs here; the patch is data.

def check_paths(*git):
    paths = read(*git, "diff", "--cached", "--name-only", "-z", "--no-renames").split("\0")[:-1]  # Without -z git quotes names.
    if not paths or any(p.startswith("scripts/factory/") or "/.git" in f"/{p}" for p in paths):
        raise SystemExit("The change is empty or touches workflows, git settings or the factory.")
    return paths


def push():
    base, issue = os.environ["BASE"], int(os.environ["ISSUE"])
    result = Path(os.environ["RESULT"])
    work = Path(tempfile.mkdtemp())
    remote = f"https://github.com/{os.environ['GH_REPO']}"
    git = ["git", "-c", "user.name=github-actions[bot]", "-c", f"user.email={BOT}+github-actions[bot]@users.noreply.github.com",
           "-c", "core.hooksPath=/dev/null", "-C", str(work)]
    sh("git", "init", "-q", work)
    sh(*git, "fetch", "-q", "--depth", "1", remote, base)
    sh(*git, "checkout", "-q", "FETCH_HEAD")
    sh(*git, "apply", "--index", result / "change.patch")
    paths = check_paths(*git)
    sh(*git, "commit", "-q", "-m", f"feat: Mac builder pilot result\n\nReplay, not for merge.\n\nRefs #{issue}")
    head = read(*git, "rev-parse", "HEAD").strip()
    output = work.parent / f"{work.name}.scan"
    # Main's scanner on the other repository: `git` reads GIT_DIR.
    sh("python3", "-m", "scripts.factory.privacy_scan", "scan",
       env=os.environ | {"BEFORE": base, "AFTER": head, "GIT_DIR": str(work / ".git"), "GITHUB_OUTPUT": str(output)})
    if output.read_text().strip() != "hit=false":
        raise SystemExit("privacy check failed")
    sh("gitleaks", "git", "--no-banner", "--redact=100", "--log-level", "error", "--ignore-gitleaks-allow",
       f"--log-opts={base}..{head}", work)
    branch = f"mac-builder/{issue}-{os.environ['GITHUB_RUN_ID']}"
    sh(*git, "-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential",
       "push", "-q", remote, f"HEAD:refs/heads/{branch}")
    print(f"Pushed {branch}: {len(paths)} files.")


WORK = {"build": build, "unit": unit, "ui": ui, "round": round_, "lint": lint}
NOW = {"brief": brief, "watch": watch, "prepare": prepare, "warmup": warmup, "slice": slice_, "finish": finish, "push": push,
       "job": job, "wait": wait, "done": done, "stuck": stuck}

if __name__ == "__main__":
    command, *rest = sys.argv[1:] or [""]
    if command in WORK:
        start(command, rest)
    elif command in NOW:
        NOW[command](*rest)
    else:
        raise SystemExit(__doc__)
