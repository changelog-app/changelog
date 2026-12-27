"""Mac builder pilot (owner 2026-12-26, ADR 0026): one Copilot agent builds a planned idea on a free GitHub Mac.

Workflow steps (.github/workflows/mac-builder.yml), run from main's copy:
  brief    issue, published plan and owner decisions, nobody else's text (read-only GitHub token)
  smoke    one short answer from the model, with github.com blocked (Linux, before any Mac)
  prepare  the base commit without history or remote, a first build, then github.com blocked
  slice    20 minutes of the agent, then the patch and notes in save/ for the upload step
  finish   job summary; `done=true` only when the agent proved its change
  push     Linux: privacy and secret scans, then a branch
Agent commands (`builder ...`): build, unit, ui, round, show, lint, areas, wait, status, done, stuck.
One of them runs at a time and outlives a slice. A build never shares the Mac with a running simulator.
"""

import base64
import hashlib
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
import threading
import time
import uuid

OWNER, BOT = 49215128, 41898282
MODEL, CLI, CREDITS = "claude-opus-5.6", "1.0.129", 3000
SLICE, RUN = 20 * 60, 172 * 60
APP_ID = "com.kivarsha.changelog"
BLOCKED = ("github.com", "www.github.com", "raw.githubusercontent.com", "codeload.github.com", "gist.github.com")
DENIED = ("sudo", "curl", "wget", "gh", "ps", "xcodebuild", "npm", "npx", "pip", "pip3", "brew", "git fetch", "git pull",
          "git clone", "git push", "git remote", "git commit", "git ls-remote")
TOOLS = "bash,read_bash,stop_bash,list_bash,view,create,edit,grep,glob,skill"
SHA = re.compile(r"[0-9a-f]{40}")
ROOT = Path(os.environ.get("RUNNER_TEMP", "/nonexistent")) / "pilot"
APP, SAVE, STATE, JOB = ROOT / "app", ROOT / "save", ROOT / "state.json", ROOT / "job.json"
DERIVED = ROOT.parent / "derived"
LIMITS = {"build": 30, "unit": 30, "ui": 40, "round": 80, "show": 10, "lint": 10}


def sh(*args, check=True, quiet=False, **options):
    out = subprocess.DEVNULL if quiet else None
    return subprocess.run([str(a) for a in args], check=check, stdout=options.pop("stdout", out), **options)


def read(*args, **options):
    return subprocess.run([str(a) for a in args], check=True, capture_output=True, text=True, **options).stdout


def load(path=STATE):
    return json.loads(path.read_text()) if path.exists() else {}


def update(**values):
    ROOT.mkdir(parents=True, exist_ok=True)
    state = load() | values
    STATE.with_suffix(".new").write_text(json.dumps(state))
    STATE.with_suffix(".new").replace(STATE)
    return state


# What the agent may read.

def plan_and_decisions(comments, until):
    """The newest published plan and the owner's own comments before `until`. An edit after it counts as unknown."""
    seen = [c for c in comments if max(c["created_at"], c["updated_at"]) < until]
    plan = [c["body"] for c in seen if c["user"]["id"] == BOT and c["body"].startswith("Factory plan (v1)")]
    if not plan:
        raise SystemExit("No published plan before that time.")
    return plan[-1], [c["body"] for c in seen if c["user"]["id"] == OWNER and not c["body"].startswith("/")]


def brief():
    repo, issue, base = os.environ["GH_REPO"], int(os.environ["ISSUE"]), os.environ["BASE"]
    until, resume = os.environ.get("UNTIL") or "9999", os.environ.get("RESUME", "")
    if not SHA.fullmatch(base) or not re.fullmatch(r"9999|\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", until):
        raise SystemExit("Need a full base SHA, and `until` like 2026-12-26T18:49:54Z.")

    def api(path):
        return json.loads(read("gh", "api", f"repos/{repo}/{path}"))

    if api(f"compare/main...{base}")["status"] not in ("behind", "identical"):
        raise SystemExit("The base commit is not on main.")
    if resume and api(f"actions/runs/{int(resume)}")["path"] != ".github/workflows/mac-builder.yml":
        raise SystemExit("`resume` is not a run of this workflow.")
    idea = api(f"issues/{issue}")
    if idea["user"]["id"] not in (OWNER, BOT):
        raise SystemExit("The issue's author is not trusted.")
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


def memory():
    """(available MB, swap MB, biggest processes). Available = free, inactive, speculative and purgeable pages."""
    text = read("vm_stat")
    size = int(re.search(r"page size of (\d+)", text)[1])
    pages = {k: int(v) for k, v in re.findall(r"Pages ([a-z]+): +(\d+)", text)}
    free = sum(pages.get(k, 0) for k in ("free", "inactive", "speculative", "purgeable")) * size >> 20
    swap = re.search(r"used = ([\d.]+)M", read("sysctl", "-n", "vm.swapusage"))
    rows = [line.split(None, 1) for line in read("ps", "-Aceo", "rss,comm").splitlines()[1:]]
    top = sorted(((int(rss) >> 10, name.strip()) for rss, name in rows), reverse=True)[:5]
    return free, round(float(swap[1])) if swap else 0, ", ".join(f"{name} {mb}" for mb, name in top)


def monitor():
    def loop():
        while True:
            try:
                free, swap, top = memory()
                line = f"{time.strftime('%H:%M:%S', time.gmtime())}\t{free}\t{swap}\t{top}"
                print("[memory MB] " + line.replace("\t", " | "), flush=True)
                with open(SAVE / "memory.tsv", "a") as log:
                    print(line, file=log)
            except (OSError, ValueError, TypeError, subprocess.SubprocessError) as error:
                print(f"[memory] {type(error).__name__}", flush=True)
            time.sleep(60)
    SAVE.mkdir(parents=True, exist_ok=True)
    threading.Thread(target=loop, daemon=True).start()


def install_cli():
    sh("npm", "install", "--global", "--silent", f"@github/copilot@{CLI}")


def copilot(prompt, session, usage, *extra):
    denied = [part for name in DENIED for part in ("--deny-tool", f"shell({name})" if " " in name else f"shell({name}:*)")]
    urls = [part for host in (*BLOCKED, "api.github.com") for part in ("--deny-url", host)]
    # The agent has a shell, so the CLI strips the key from every command it starts, and masks it.
    # GITHUB_ENV and the like would reach later steps of this job.
    env = {k: v for k, v in os.environ.items() if k not in ("GITHUB_ENV", "GITHUB_PATH", "GITHUB_OUTPUT", "GITHUB_STEP_SUMMARY")}
    env |= {"COPILOT_HOME": str(ROOT / "home"), "PATH": f"{ROOT / 'tools'}:{env['PATH']}"}
    return subprocess.Popen(
        ["copilot", "-p", prompt, "--model", MODEL, "--session-id", session, "--available-tools", TOOLS, "--allow-all-tools",
         "--allow-all-paths", *denied, *urls, "--secret-env-vars=COPILOT_GITHUB_TOKEN,GH_TOKEN,GITHUB_TOKEN",
         "--disable-builtin-mcps", "--no-ask-user", "--no-auto-update", "--sync-session=off", "--stream", "off",
         "--max-ai-credits", str(CREDITS), "--usage-output-file", str(usage), *extra], cwd=APP, env=env)


def smoke():
    APP.mkdir(parents=True, exist_ok=True)
    install_cli()
    block_github()
    usage = ROOT / "usage.json"
    code = copilot("Reply with the single word ready.", "00000000-0000-4000-8000-000000000001", usage).wait(timeout=300)
    print(f"exit {code}, {json.loads(usage.read_text())['totalNanoAiu'] / 1e9:.2f} credits")
    raise SystemExit(code)


def prepare():
    update(started=time.time(), base=os.environ["BASE"], issue=os.environ["ISSUE"], builds=0, passed={},
           session=str(uuid.uuid4()))
    monitor()
    main = Path(os.environ["GITHUB_WORKSPACE"])
    tools = ROOT / "tools"
    tools.mkdir()
    shutil.copy(main / "scripts/mac_builder.py", tools)
    shutil.copy(main / ".github/mac-builder/prompt.md", ROOT)
    (tools / "builder").write_text(f'#!/bin/bash\nexec python3 -I "{tools}/mac_builder.py" "$@"\n')
    (tools / "builder").chmod(0o755)
    # Main may hold the shipped answer of a replay.
    for path in main.iterdir():
        shutil.rmtree(path) if path.is_dir() and not path.is_symlink() else path.unlink()
    APP.mkdir()
    sh("git", "init", "-q", APP)
    sh("git", "-C", APP, "fetch", "-q", "--depth", "1", f"https://github.com/{os.environ['GH_REPO']}", os.environ["BASE"])
    sh("git", "-C", APP, "checkout", "-q", "FETCH_HEAD")
    (APP / ".git/FETCH_HEAD").unlink()
    notes = SAVE / "notes.md"
    saved = sorted((ROOT / "resume").glob("mac-builder-*"), key=lambda p: int(p.name.rsplit("-", 1)[1]))
    if saved:
        patch = saved[-1] / "change.patch"
        if patch.exists() and patch.stat().st_size:
            sh("git", "-C", APP, "apply", "--exclude=.github/*", patch)
        shutil.copy(saved[-1] / "notes.md", notes)
        print(f"Continues from {saved[-1].name}.")
    else:
        notes.write_text("# Notes\n")
    install_cli()
    build(first=True)
    block_github()


def scrub(folder, key):
    """The key must never leave in an artifact. Artifacts are public and unmasked."""
    raw = key.encode()
    forms = [raw, *(base64.b64encode(b"x" * pad + raw)[4:-4] for pad in range(3))]
    if any(form in path.read_bytes() for path in folder.rglob("*") if path.is_file() for form in forms):
        shutil.rmtree(folder)
        update(finished="key")
        raise SystemExit("::error::The Copilot key was in the saved files. They were deleted and the run stopped.")


def patch():
    sh("git", "add", "-AN", cwd=APP)
    return subprocess.run(["git", "diff", "--binary", "HEAD"], cwd=APP, check=True, capture_output=True).stdout


def commands():
    """What the agent ran, for the audit afterwards. Not the whole session: it repeats the CLI's own instructions."""
    for log in (ROOT / "home/session-state").glob("*/events.jsonl"):
        for line in log.read_text(errors="replace").splitlines():
            event = json.loads(line)
            if event.get("type") == "tool.execution_start":
                data = event["data"]
                args = data.get("arguments") or {}
                yield f"{event.get('timestamp', '')} {data['toolName']}: {args.get('command') or args.get('path') or args.get('pattern') or args}"


def slice_():
    state = load()
    if state.get("finished"):
        return print(f"Already finished: {state['finished']}.")
    monitor()
    end = min(time.time() + SLICE, state["started"] + RUN)
    usage, turns = ROOT / "usage.json", 0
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
            agent.wait(timeout=left)
        except subprocess.TimeoutExpired:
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
    (SAVE / "change.patch").write_bytes(patch())
    (SAVE / "commands.txt").write_text("\n".join(commands()) + "\n")
    (SAVE / "state.json").write_text(json.dumps(load(), indent=1))
    scrub(SAVE, os.environ["COPILOT_GITHUB_TOKEN"])


def finish():
    state, rows = load(), [r.split("\t") for r in (SAVE / "memory.tsv").read_text().splitlines()]
    done = state.get("finished") == "done"
    text = "\n".join([
        f"### Mac builder: {state.get('finished', 'ran out of time')}", "",
        f"- Start to end: {round((state.get('ended', time.time()) - state['started']) / 60)} min",
        f"- Builds: {state['builds']}", f"- Credits: {state.get('credits', 'unknown')}",
        f"- Lowest available memory: {min(int(r[1]) for r in rows)} MB, highest swap: {max(int(r[2]) for r in rows)} MB",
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


def boot(erase=True):
    udid = phone()
    if erase:
        sh("xcrun", "simctl", "shutdown", "all")
        sh("xcrun", "simctl", "erase", udid)
    sh("xcrun", "simctl", "bootstatus", udid, "-b", quiet=True)
    return udid


def shrink(paths):
    out = SAVE / "pictures"
    out.mkdir(parents=True, exist_ok=True)
    for name, path in paths:
        sh("sips", "-Z", "1100", path, "--out", out / f"{name}.png", quiet=True)
        print(f"picture: {out / name}.png")


def test(names, *options):
    bundle = ROOT / "test.xcresult"
    shutil.rmtree(bundle, ignore_errors=True)
    try:
        xcodebuild(*options, "-parallel-testing-enabled", "NO", *(f"-only-testing:{n}" for n in names),
                   "-resultBundlePath", bundle, "test-without-building")
    finally:
        out = ROOT / "attachments"
        shutil.rmtree(out, ignore_errors=True)
        if bundle.exists():
            sh("xcrun", "xcresulttool", "export", "attachments", "--path", bundle, "--output-path", out, quiet=True, check=False)
        if (out / "manifest.json").exists():
            files = [a for t in json.loads((out / "manifest.json").read_text()) for a in t["attachments"]]
            shrink([(re.sub(r"_\d+_[0-9A-F-]{36}|\.png$", "", a["suggestedHumanReadableName"]), out / a["exportedFileName"])
                    for a in files if a["exportedFileName"].endswith(".png")])


def unit():
    mark = tree()
    build()
    boot()
    test(["QuickLogUnit", "CoreAppTests"])
    passed("unit", mark)


def ui(*names):
    build()
    os.environ["TEST_RUNNER_FRESH_QUICK_LOG_SIMULATOR"] = "1"
    for look in ("light", "dark"):
        chosen = [n if n.startswith("QATour/") else f"QuickLogUITests/{n}" for n in names if n.endswith("Dark") == (look == "dark")]
        if chosen:
            sh("xcrun", "simctl", "ui", boot(), "appearance", look)
            test(chosen)


def touched():
    """The areas and later pages the real round would pick, from the same rule."""
    rule = runpy.run_path(str(APP / "scripts/ci_paths.py"))
    sh("git", "add", "-AN", cwd=APP)
    files = []
    for name in read("git", "diff", "--name-only", "--no-renames", "HEAD", cwd=APP).splitlines():
        lines = read("git", "diff", "--no-renames", "HEAD", "--", name, cwd=APP).splitlines(keepends=True)
        start = next((i for i, line in enumerate(lines) if line.startswith("@@")), len(lines))
        files.append({"filename": name, "patch": "".join(lines[start:])})
    plan = (ROOT / "plan.md").read_text()
    halves = [half for half in rule["shares"](rule["areas"](files, plan)) if half != "none"]
    return ",".join(halves) or "none", ",".join(rule["pages"](plan))


def round_():
    mark, temp = tree(), ROOT.parent
    areas, planned = touched()
    print(f"areas: {areas}")
    for path in [*temp.glob("*.xcresult"), *temp.glob("quick-log-*"), temp / "ci-ios-failure", temp / "failed-tests.jsonl"]:
        shutil.rmtree(path, ignore_errors=True) if path.is_dir() else path.unlink(missing_ok=True)
    sh("xcrun", "simctl", "shutdown", "all")
    sh("xcrun", "simctl", "erase", phone())
    sh("xcodegen", "generate", "--quiet", cwd=APP)
    if load().get("built") != mark:
        update(builds=load()["builds"] + 1)
    env = os.environ | {"AREAS": areas, "PLANNED": planned, "FAST_FAIL": "false"}
    try:
        sh("bash", "scripts/ci-ios.sh", "test", cwd=APP, env=env)
        if areas != "none":
            sh("bash", "scripts/ci-ios.sh", "extract", "test", cwd=APP, env=env)
    finally:
        sh("bash", "scripts/ci-ios.sh", "failures", "test", cwd=APP, env=env, check=False)
        shots = [*temp.glob("quick-log-shots/*.png"), *temp.glob("ci-ios-failure/*/*.png")]
        shrink([(p.stem if p.parent.name == "quick-log-shots" else f"failure-{p.stem}", p) for p in shots])
    update(built=mark)
    passed("round", mark)


def show(name, *args):
    if not re.fullmatch(r"[a-z0-9-]+", name):
        raise SystemExit("usage: builder show NAME [launch arguments]")
    build()
    udid = boot(erase=False)
    sh("xcrun", "simctl", "install", udid, DERIVED / "Build/Products/Debug-iphonesimulator/Changelog.app")
    for look in ("light", "dark"):
        sh("xcrun", "simctl", "ui", udid, "appearance", look)
        sh("xcrun", "simctl", "launch", "--terminate-running-process", udid, APP_ID, *args, quiet=True)
        time.sleep(6)
        shot = ROOT / "shot.png"
        sh("xcrun", "simctl", "io", udid, "screenshot", shot, quiet=True)
        shrink([(f"{name}-{look}", shot)])
    passed("show", tree())


def lint():
    mark = tree()
    sh("xcrun", "swift", "format", "lint", "--strict", "--recursive", "App", "Packages/Core/Sources", "Packages/Core/Tests", cwd=APP)
    if shutil.which("swiftlint"):
        sh("swiftlint", "lint", "--strict", "--quiet", cwd=APP)
    else:
        print("swiftlint is not on this Mac: keep files at 380 lines and type bodies at 235 at most.")
    sh("python3", "-m", "unittest", "tests.test_ci_paths", "tests.test_ci_ios", "tests.test_pebble_tokens",
       "tests.test_target_sources", cwd=APP)
    passed("lint", mark)


def done():
    mark, marks = tree(), load().get("passed", {})
    missing = [name for name in ("round", "show", "lint") if marks.get(name) != mark]
    if not patch():
        missing.append("a change")
    if missing:
        raise SystemExit(f"Not done. Missing for the current code: {', '.join(missing)}.")
    update(finished="done", ended=time.time())
    print("Done. End your turn.")


def stuck(*reason):
    update(finished="stuck", ended=time.time(), reason=" ".join(reason)[:500])
    print("Noted. End your turn.")


def status():
    state, mark = load(), tree()
    print(f"left in this run: {round((state['started'] + RUN - time.time()) / 60)} min; builds: {state['builds']}")
    for name in ("unit", "round", "show", "lint"):
        print(f"{name}: {'green' if state.get('passed', {}).get(name) == mark else 'not run on the current code'}")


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
    print(f"`builder {job['name']}`: {'passed' if code == 0 else f'FAILED ({code})'}. Full log: {job['log']}")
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
    paths = read(*git, "diff", "--cached", "--name-only", "--no-renames").splitlines()
    if not paths or any(p.startswith((".git", "scripts/factory/")) for p in paths):
        raise SystemExit("The change is empty or touches workflows, git settings or the factory.")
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


WORK = {"build": build, "unit": unit, "ui": ui, "round": round_, "show": show, "lint": lint}
NOW = {"brief": brief, "smoke": smoke, "prepare": prepare, "slice": slice_, "finish": finish, "push": push, "job": job,
       "wait": wait, "status": status, "done": done, "stuck": stuck, "areas": lambda: print(touched()[0])}

if __name__ == "__main__":
    command, *rest = sys.argv[1:] or [""]
    if command in WORK:
        start(command, rest)
    elif command in NOW:
        NOW[command](*rest)
    else:
        raise SystemExit(__doc__)
