#!/usr/bin/env ruby
# frozen_string_literal: true

require "yaml"

module FactoryWorkflowInvariants
  CI = ".github/workflows/ci.yml"
  SUPABASE = ".github/workflows/supabase-deploy.yml"
  SUPABASE_CHECK = ".github/workflows/supabase-sync-check.yml"
  # Coordinator 2026-12-21 (owner sync trial): public output. The only secret step prints the counting script's fixed
  # aggregate table, redacted, to the log and job summary (run 50757884967: summary-only hid the failure); any other
  # step or command could echo raw rows.
  SUPABASE_CHECK_RUN = <<~SH
    echo "::add-mask::$SUPABASE_PROJECT_ID"
    set -o pipefail
    python3 -I scripts/supabase_sync_check.py | python3 -I scripts/supabase_redact.py | tee -a "$GITHUB_STEP_SUMMARY"
  SH
  SUPABASE_CHECK_ENV = {
    "SUPABASE_ACCESS_TOKEN" => "${{ secrets.SUPABASE_ACCESS_TOKEN }}", "SUPABASE_PROJECT_ID" => "${{ vars.SUPABASE_PROJECT_ID }}",
    "HOURS" => "${{ inputs.hours }}", "SINCE" => "${{ inputs.since }}", "UNTIL" => "${{ inputs.until }}"
  }.freeze
  # Owner 2026-12-31 (from chat): external TestFlight group. Linux only; Apple's key in one fixed step, GitHub's write token
  # in another (no `env` above the steps), nothing from the triggering run but that it was a push.
  EXTERNAL = ".github/workflows/testflight-external.yml"
  EXTERNAL_ENV = {
    "TESTFLIGHT_EXTERNAL_GROUP" => "${{ vars.TESTFLIGHT_EXTERNAL_GROUP }}", "ASC_APP_ID" => "${{ vars.ASC_APP_ID }}",
    "ASC_KEY_ID" => "${{ secrets.ASC_KEY_ID }}", "ASC_ISSUER_ID" => "${{ secrets.ASC_ISSUER_ID }}", "ASC_KEY_P8" => "${{ secrets.ASC_KEY_P8 }}"
  }.freeze
  EXTERNAL_TELL = {
    "GH_TOKEN" => "${{ github.token }}", "GH_REPO" => "${{ github.repository }}", "STATE" => "${{ steps.send.outputs.state }}",
    "BUILD" => "${{ steps.send.outputs.build }}", "REVIEW" => "${{ steps.send.outputs.review }}"
  }.freeze
  CONTROLLER = ".github/workflows/factory-controller.yml"
  PLANNER = ".github/workflows/factory-planner.lock.yml"
  REVIEW = ".github/workflows/factory-review.lock.yml"
  # Owner 2026-12-26 (ADR 0026), pilot by hand, owner's account only. The Mac never gets a write token.
  BUILDER = ".github/workflows/mac-builder.yml"
  TIMER = ".github/workflows/feed-timer.yml"
  MACS = [CI, BUILDER, TIMER].freeze
  BY_OWNER = ["github.actor_id == '49215128'", "github.triggering_actor == 'kivarsha'"].freeze
  DIAGNOSE = ".github/workflows/factory-diagnose.lock.yml"
  PROJECT = ".github/workflows/factory-project.yml"
  # The one smaller checkout: all of the commit but the design mockups. Never where the private word list is: scans read it all.
  LEAN = { "sparse-checkout" => "/*\n!/docs/design/mockups/", "sparse-checkout-cone-mode" => false }.freeze
  GH_AW = [PLANNER, REVIEW, DIAGNOSE].freeze
  PIN = %r{\A[a-z0-9_-]+/[a-z0-9_.-]+(?:/[a-z0-9_-]+)*@[0-9a-f]{40}\z}i
  REQUIRED = %w[ci-core ci-ios].freeze
  MAIN = "github.ref == 'refs/heads/main'"
  DELETE_KEY = { "name" => "Delete the API key file", "if" => "always()", "run" => 'rm -rf "$RUNNER_TEMP/asc"' }.freeze
  TESTFLIGHT_VARS = %w[ASC_APP_ID SUPABASE_URL SUPABASE_PUBLISHABLE_KEY SENTRY_DSN].freeze
  # Owner 2026-12-22: the TestFlight job that gets a Mac builds the newest tested app commit on main. Only this pinned
  # picker may name it (main push runs, reachable from main, same proof gate; doubt → github.sha).
  TESTFLIGHT_PICK = 'python3 -I scripts/ci_flow.py latest | tee -a "$GITHUB_OUTPUT" >> "$GITHUB_STEP_SUMMARY"'
  TESTFLIGHT_REF = "${{ steps.target.outputs.sha }}"
  APP_TOKEN = "actions/create-github-app-token"
  CI_GUARDS = [
    "!cancelled()", "always()",
    "!cancelled() && (github.ref != 'refs/heads/main' || (github.event_name != 'workflow_dispatch' && github.event_name != 'schedule'))",
    # ci-ios gates PRs; main push shards report red to the factory (owner test-time plan A, coordinator 2026-12-19).
    # Owner 2026-12-15: PRs touching no TRIGGERS path skip it (scripts/ci_paths.py, pinned by tests/test_ci_paths.py).
    # Owner 2026-12-26: merge groups skip it; admission checks the PR's own round (admission.round_done).
    "!cancelled() && github.event_name != 'merge_group' && needs.paths.outputs.skip != 'true' && github.ref != 'refs/heads/main'"
  ].freeze

  # Owner decision 2026-12-17: iOS 27 only, iOS 27 SDK. Each macOS label has one pinned Xcode; only the Swift CodeQL
  # `build` stays on macos-26 + Xcode 26.6 (CodeQL can't trace Xcode 27 or analyze Swift 6.4).
  XCODE = { "xcode-27" => "27.2", "macos-26" => "26.6" }.freeze
  RELEASE_RUNNERS = XCODE.keys.freeze
  # Names only. A matching environment does not grant another job access.
  SECRET_JOBS = {
    "supabase-deploy.yml" => { "deploy" => %w[supabase SUPABASE_ACCESS_TOKEN SUPABASE_DB_PASSWORD] },
    "supabase-sync-check.yml" => { "check" => %w[supabase SUPABASE_ACCESS_TOKEN] },
    "ci.yml" => { "testflight" => %w[testflight ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_P8 SENTRY_AUTH_TOKEN SENTRY_ORG] },
    "testflight-external.yml" => { "send" => %w[testflight ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_P8] },
    "mac-builder.yml" => {
      "build" => %w[factory COPILOT_GITHUB_TOKEN], "push" => %w[factory FACTORY_PRIVACY_DENYLIST],
      "say" => %w[factory FACTORY_PRIVACY_DENYLIST],
      # Owner 2026-12-28 (from chat): the App opens the builder's pull requests, with a token for pull requests only.
      "open" => %w[factory-write FACTORY_APP_PRIVATE_KEY]
    },
    # Owner 2026-12-17: always latest. Copilot token lists and probes models; the App opens the bump PR.
    "factory-models.yml" => {
      "resolve" => %w[factory COPILOT_GITHUB_TOKEN], "propose" => %w[factory-write FACTORY_APP_PRIVATE_KEY]
    },
    # Owner 2026-12-22 (ADR 0021): Project sync; the App reads and writes only the org Project.
    "factory-project.yml" => { "sync" => %w[factory-write FACTORY_APP_PRIVATE_KEY] },
    "factory-controller.yml" => {
      "assign" => %w[factory-assign GH_AW_AGENT_TOKEN], "repair" => %w[factory-assign GH_AW_AGENT_TOKEN],
      # Owner 2026-12-28 (from chat, ADR 0026): starts a build of his again that GitHub never gave a Mac.
      "builder-restart" => %w[factory-assign GH_AW_AGENT_TOKEN],
      # Owner 2026-12-21 (ADR 0020): checkout-free relay assigns the designer and posts its `@copilot` rounds.
      "design-relay" => %w[factory-assign GH_AW_AGENT_TOKEN],
      "enable" => %w[factory-write FACTORY_APP_PRIVATE_KEY], "autonomy" => %w[factory-write FACTORY_APP_PRIVATE_KEY],
      "privacy" => %w[factory FACTORY_PRIVACY_DENYLIST], "privacy-revert" => %w[factory-write FACTORY_APP_PRIVATE_KEY],
    },
    "factory-planner.lock.yml" => {
      "pre_activation" => %w[factory GITHUB_TOKEN], "deduplicate" => %w[factory COPILOT_GITHUB_TOKEN],
      "detection" => %w[factory COPILOT_GITHUB_TOKEN],
      "conclusion" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN], "safe_outputs" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN],
      "activation" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN GH_AW_GITHUB_MCP_SERVER_TOKEN COPILOT_GITHUB_TOKEN],
      "agent" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN GH_AW_GITHUB_MCP_SERVER_TOKEN COPILOT_GITHUB_TOKEN]
    },
    "factory-review.lock.yml" => {
      "pre_activation" => %w[factory GITHUB_TOKEN], "detection" => %w[factory COPILOT_GITHUB_TOKEN],
      "conclusion" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN], "safe_outputs" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN],
      "activation" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN GH_AW_GITHUB_MCP_SERVER_TOKEN COPILOT_GITHUB_TOKEN],
      "agent" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN GH_AW_GITHUB_MCP_SERVER_TOKEN COPILOT_GITHUB_TOKEN]
    },
    "factory-diagnose.lock.yml" => {
      "pre_activation" => %w[factory GITHUB_TOKEN], "detection" => %w[factory COPILOT_GITHUB_TOKEN],
      "conclusion" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN], "safe_outputs" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN],
      "activation" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN GH_AW_GITHUB_MCP_SERVER_TOKEN COPILOT_GITHUB_TOKEN],
      "agent" => %w[factory GITHUB_TOKEN GH_AW_GITHUB_TOKEN GH_AW_GITHUB_MCP_SERVER_TOKEN COPILOT_GITHUB_TOKEN]
    }
  }.freeze

  def self.parse(text)
    stream = Psych.parse_stream(text)
    raise ArgumentError, "expected one workflow" unless stream.children.size == 1
    root = stream.children.first.root
    raise ArgumentError, "missing on event" unless root.is_a?(Psych::Nodes::Mapping) &&
      root.children.each_slice(2).any? { |key, _| key.is_a?(Psych::Nodes::Scalar) && key.value == "on" }
    stream.each do |node|
      next unless node.is_a?(Psych::Nodes::Mapping)
      keys = node.children.each_slice(2).map do |k, _|
        raise ArgumentError, "invalid mapping key" unless k.is_a?(Psych::Nodes::Scalar)
        k.value.downcase
      end
      raise ArgumentError, "ambiguous keys" unless keys.uniq == keys && !keys.include?("<<")
    end
    YAML.safe_load(text, aliases: false)
  end

  def self.mapping(value)
    raise ArgumentError, "expected mapping with lowercase keys" unless value.is_a?(Hash) &&
      value.keys.all? { |key| key == true || (key.is_a?(String) && key == key.downcase) }
    value
  end

  def self.references(value, context, implicit: false)
    case value
    when String
      expressions = implicit ? [value] : value.scan(/\$\{\{((?:'(?:''|[^'])*'|[^'}]|\}(?!\}))*+)\}\}/m).flatten
      expressions.flat_map { |e| e.scan(/\b#{context}\b(?:\s*\.\s*([a-z_]\w*))?/i).flatten.map { |s| s&.upcase } }
    when Hash then value.flat_map { |k, v| references(k, context) + references(v, context, implicit: k == "if") }
    when Array then value.flat_map { |v| references(v, context) }
    else []
    end
  end

  def self.secrets(value)
    references(value, "secrets")
  end

  def self.testflight_vars?(value)
    !(references(value, "vars") & (TESTFLIGHT_VARS + [nil])).empty?
  end

  def self.check_testflight_steps(steps)
    # Unguarded: missing settings must fail the upload step, never skip it (#338 outage).
    upload = steps.select { |s| s["run"] == "bash scripts/testflight-upload.sh" }
    raise ArgumentError, "missing unconditional TestFlight upload" unless upload.size == 1 && !upload.first.key?("if")
    picked = steps.index { |s| s["with"].is_a?(Hash) && s["with"]["ref"] == TESTFLIGHT_REF }
    if picked
      pickers = steps.each_index.select { |i| steps[i]["id"] == "target" }
      raise ArgumentError, "unpinned TestFlight commit picker" unless pickers.size == 1 && pickers.first < picked &&
        steps[pickers.first]["run"] == TESTFLIGHT_PICK && (steps[pickers.first].keys - %w[name id env run]).empty?
    end
    steps.each do |s|
      if s.equal?(upload.first)
        vars = s.fetch("env", {})
        raise ArgumentError, "missing TestFlight variable" unless TESTFLIGHT_VARS.all? { |key| vars[key] == "${{ vars.#{key} }}" }
        s = s.merge("env" => vars.except(*TESTFLIGHT_VARS))
      end
      raise ArgumentError, "unexpected TestFlight variable reference" if testflight_vars?(s)
      # Sentry gets symbols after the release, or not at all: one fixed step that can't fail the job. It runs Sentry's tool,
      # so Apple's key file is gone by then.
      next if (secrets(s) & %w[SENTRY_AUTH_TOKEN SENTRY_ORG]).empty?
      raise ArgumentError, "Sentry secrets outside the symbol upload" unless s["run"] == "bash scripts/upload-symbols.sh" &&
        s["continue-on-error"] == true && s["env"].keys.sort == %w[SENTRY_AUTH_TOKEN SENTRY_ORG] &&
        steps.index(DELETE_KEY)&.between?(steps.index(upload.first) + 1, steps.index(s) - 1)
    end
  end

  def self.condition(job)
    job["if"].to_s.strip.delete_prefix("${{").delete_suffix("}}").strip
  end

  # Require a top-level conjunct. A nested guard or `guard || true` is not a guard.
  def self.main_only?(job, *other_guards)
    parts = [+""]
    depth = 0
    condition(job).scan(/'(?:''|[^'])*'|&&|\|\||./m).each do |token|
      return false if depth.zero? && token == "||"
      if depth.zero? && token == "&&"
        parts << +""
      else
        depth += 1 if token == "("
        depth -= 1 if token == ")"
        return false if depth.negative?
        parts.last << token
      end
    end
    depth.zero? && ([MAIN, *other_guards] - parts.map(&:strip)).empty?
  end

  def self.validate(path, text, trusted)
    workflow = mapping(parse(text))
    events = workflow.fetch("on", workflow[true])
    raise ArgumentError, "ambiguous events" if workflow.key?("on") && workflow.key?(true)
    events = mapping(events.is_a?(Hash) ? events : Array(events).to_h { |e| [e, nil] })
    raise ArgumentError, "unsafe trigger" if events.empty? || events.key?("pull_request_target") || events.key?("workflow_call")
    raise ArgumentError, "workflow privileges" unless workflow["permissions"] == {} && secrets(workflow.except("jobs")).empty?
    jobs = workflow.fetch("jobs")
    raise ArgumentError, "missing jobs" unless jobs.is_a?(Hash) && !jobs.empty?
    if path == SUPABASE
      raise ArgumentError, "untrusted Supabase deploy" unless
        events.except("workflow_dispatch") == { "push" => { "branches" => ["main"], "paths" => ["supabase/**"] } } &&
        [nil, {}].include?(events["workflow_dispatch"]) &&
        workflow["concurrency"] == { "group" => "supabase-deploy", "cancel-in-progress" => false } &&
        jobs.keys == ["deploy"] && jobs.dig("deploy", "if") == "github.ref == 'refs/heads/main'" &&
        jobs.dig("deploy", "runs-on") == "ubuntu-24.04" &&
        jobs.dig("deploy", "permissions") == { "contents" => "read" } && jobs.dig("deploy", "environment") == "supabase"
    end
    if path == SUPABASE_CHECK
      steps = Array(jobs.dig("check", "steps"))
      raise ArgumentError, "untrusted Supabase check" unless
        events.keys == ["workflow_dispatch"] && jobs.keys == ["check"] &&
        workflow["concurrency"] == { "group" => "supabase-sync-check", "cancel-in-progress" => false } &&
        jobs.dig("check", "if") == MAIN && jobs.dig("check", "runs-on") == "ubuntu-24.04" &&
        jobs.dig("check", "permissions") == { "contents" => "read" } && jobs.dig("check", "environment") == "supabase" &&
        steps.size == 2 && steps[0].is_a?(Hash) && steps[0]["uses"].to_s.start_with?("actions/checkout@") &&
        steps[1].is_a?(Hash) && steps[1].keys.sort == %w[env name run] && steps[1]["run"] == SUPABASE_CHECK_RUN &&
        steps[1]["env"] == SUPABASE_CHECK_ENV
    end
    if path == EXTERNAL
      steps = Array(jobs.dig("send", "steps"))
      raise ArgumentError, "untrusted TestFlight group job" unless
        events.keys.sort == %w[schedule workflow_dispatch workflow_run] && [nil, {}].include?(events["workflow_dispatch"]) &&
        events["workflow_run"] == { "workflows" => ["CI"], "types" => ["completed"], "branches" => ["main"] } &&
        workflow["concurrency"] == { "group" => "testflight-external", "cancel-in-progress" => false } &&
        (workflow.keys - ["name", "on", true, "permissions", "concurrency", "jobs"]).empty? && jobs.keys == ["send"] &&
        jobs["send"].keys.sort == %w[environment if permissions runs-on steps timeout-minutes] &&
        jobs.dig("send", "if") == "#{MAIN} && (github.event_name != 'workflow_run' || github.event.workflow_run.event == 'push')" &&
        jobs.dig("send", "runs-on") == "ubuntu-24.04" && jobs.dig("send", "permissions") == { "contents" => "read", "issues" => "write" } &&
        steps.size == 3 && steps.all?(Hash) && steps[0]["uses"].to_s.start_with?("actions/checkout@") &&
        steps[1].keys.sort == %w[env id name run] && steps[1]["env"] == EXTERNAL_ENV &&
        steps[1]["run"] == "python3 -m scripts.testflight_external send" &&
        steps[2].keys.sort == %w[env if name run] && steps[2]["env"] == EXTERNAL_TELL &&
        steps[2]["run"] == "python3 -m scripts.testflight_external tell"
    end
    if path == CI
      raise ArgumentError, "TestFlight variables outside release steps" if testflight_vars?(workflow.except("jobs"))
      raise ArgumentError, "required checks missing or filtered" unless (REQUIRED - jobs.keys).empty? &&
        events.key?("pull_request") && [nil, {}].include?(events["pull_request"]) &&
        events["merge_group"] == { "types" => ["checks_requested"] } && events["push"] == { "branches" => ["main"] }
      # Coordinator 2026-12-16: required ci-ios gates parallel macOS shards; a soft shard softens the check.
      shards = Array(jobs.dig("ci-ios", "needs")) - %w[proof paths]
      soft = shards.reject { |id| jobs[id].is_a?(Hash) && jobs[id].fetch("continue-on-error", false) == false && !jobs[id].key?("strategy") }
      raise ArgumentError, "required check shard softened" unless soft.empty?
    end
    planner = GH_AW.include?(path)
    raise ArgumentError, "untrusted planner run" if planner && !(events.keys - %w[issues workflow_dispatch]).empty?
    raise ArgumentError, "untrusted review run" if [REVIEW, DIAGNOSE].include?(path) && events.keys != ["workflow_dispatch"]
    if path == BUILDER
      raise ArgumentError, "untrusted Mac builder" unless events.keys == ["workflow_dispatch"] &&
        jobs.keys == %w[start build push open say] && jobs.values.all? { |job| job.is_a?(Hash) && main_only?(job, *BY_OWNER) } &&
        jobs.values.map { |job| job["runs-on"] } == %w[ubuntu-24.04 xcode-27 ubuntu-24.04 ubuntu-24.04 ubuntu-24.04] &&
        jobs.transform_values { |job| job["needs"] } == { "start" => nil, "build" => "start", "push" => %w[start build],
                                                          "open" => %w[start push], "say" => %w[start build] } &&
        %w[start build].all? { |id| jobs[id]["permissions"] == %w[actions contents issues pull-requests].to_h { |scope| [scope, "read"] } } &&
        jobs["push"]["permissions"] == { "contents" => "write", "issues" => "read", "pull-requests" => "read" } &&
        jobs["open"]["permissions"] == %w[contents issues pull-requests].to_h { |scope| [scope, "read"] } &&
        jobs["say"]["permissions"] == { "contents" => "read", "issues" => "write", "pull-requests" => "write" }
    end
    jobs.each do |id, job|
      mapping(job)
      raise ArgumentError, "dynamic runner" if MACS.include?(path) && job["runs-on"].to_s.include?("${{")
      if MACS.include?(path) && (job["runs-on"].to_s.match?(/\A(?:macos|xcode)/) || XCODE.key?(job["runs-on"]))
        version = XCODE[job["runs-on"]]
        raise ArgumentError, "unpinned Xcode" unless version && (job["runs-on"] == "xcode-27" || (path == CI && id == "build")) &&
          job["env"].is_a?(Hash) && job["env"]["DEVELOPER_DIR"] == "/Applications/Xcode_#{version}.app/Contents/Developer" &&
          Array(job["steps"]).any? { |s| s.is_a?(Hash) && s["run"] == "bash scripts/require-xcode.sh #{version}" && !s.key?("if") }
      end
      # Coordinator 2026-12-17: the Swift CodeQL cache reuses package outputs only. Every repo target recompiles under
      # the tracer: purge before `codeql init`, tripwire in the traced build.
      steps = Array(job["steps"]).select { |s| s.is_a?(Hash) }
      if path == CI && steps.any? { |s| s["uses"].to_s.start_with?("actions/cache") }
        init = steps.index { |s| s["uses"].to_s.start_with?("github/codeql-action/init@") }
        purge = steps.index { |s| s["run"].to_s.include?('rm -rf "$build/Intermediates.noindex/Changelog.build"') }
        traced = init && steps[init..].find { |s| s["run"].to_s.include?("xcodebuild") }
        raise ArgumentError, "CodeQL cache without full repo recompile" unless id == "build" && purge && init &&
          purge < init && traced["run"].include?("for target in Changelog ChangelogWidgets Core; do")
      end
      perm = mapping(job.fetch("permissions", {}))
      raise ArgumentError, "invalid permissions" unless (perm.values - %w[none read write]).empty?
      writes = perm.select { |_, v| v == "write" }.keys
      raise ArgumentError, "workflow token exceeds write ceiling" unless
        (writes - %w[actions issues pull-requests] - (planner ? ["id-token"] : []) -
          (path == BUILDER && id == "push" ? ["contents"] : [])).empty?
      label = job.fetch("name", id)
      raise ArgumentError, "dynamic check identity" unless label.is_a?(String) && !label.include?("${{")
      if REQUIRED.include?(label.downcase) || (path == CI && REQUIRED.include?(id))
        raise ArgumentError, "required check spoofed or skippable" unless path == CI && REQUIRED.include?(id) &&
          id == job.fetch("name", id) && job.fetch("continue-on-error", false) == false && !job.key?("strategy") &&
          ((job["if"].nil? && !job.key?("needs")) || CI_GUARDS.include?(condition(job)))
      end
      raise ArgumentError, "reusable workflow or forwarded secrets" if job.key?("uses") || job.key?("secrets")
      env = job["environment"]
      env = mapping(env)["name"] if env.is_a?(Hash)
      scope, *allowed = SECRET_JOBS.dig(path.delete_prefix(".github/workflows/"), id)
      raise ArgumentError, "wrong job environment" if scope && scope != env
      if job.key?("environment")
        raise ArgumentError, "unverified environment" unless
          (scope || "factory") == env && trusted.include?(env)
      end
      raise ArgumentError, "secret outside allowlist" unless (secrets(job) - allowed).empty? && secrets(job.except("steps")).empty?
      privileged = env || !writes.empty?
      main_push = path == CI && main_only?(job, "github.event_name == 'push'") &&
        RELEASE_RUNNERS.include?(job["runs-on"])
      # Owner decision 2026-12-14: one main-push TestFlight job may hold App Store Connect secrets on the iOS runner.
      release = main_push && id == "testflight" && env == "testflight" && writes.empty?
      if path == CI
        raise ArgumentError, "TestFlight variables outside release steps" if testflight_vars?(release ? job.except("steps") : job)
      end
      release ||= path == BUILDER && id == "build" && env == "factory" && job["runs-on"] == "xcode-27"
      if privileged
        raise ArgumentError, "untrusted execution environment" unless
          (release || job["runs-on"].to_s.match?(/\Aubuntu-(?:slim|latest|[0-9]{2}\.04)\z/)) &&
          (job.keys & %w[container services defaults]).empty? && !workflow.key?("defaults")
      end
      push = events["push"]
      branch_event = events.key?("pull_request") || events.key?("merge_group") ||
        (events.key?("push") && !(push.is_a?(Hash) && push["branches"] == ["main"] && (push.keys - %w[branches paths paths-ignore]).empty?))
      if privileged && !release
        raise ArgumentError, "untrusted privileged trigger" unless
          (events.keys - %w[issues issue_comment workflow_run workflow_dispatch schedule push pull_request]).empty?
        raise ArgumentError, "branch dispatch privileges" if events.key?("workflow_dispatch") && !env && !main_only?(job)
      end
      if privileged && !release && (branch_event || path == CONTROLLER)
        raise ArgumentError, "untrusted branch privileges" unless path == CONTROLLER && main_only?(job) &&
          events["pull_request"] == { "types" => ["closed"] } && !events.key?("merge_group") &&
          [nil, { "branches" => ["main"] }].include?(events["push"])
      end
      raise ArgumentError, "cache with credentials" if privileged && job.key?("cache-mode") &&
        !(planner && job["cache-mode"] == "read")
      steps = job.fetch("steps")
      raise ArgumentError, "invalid steps" unless steps.is_a?(Array) && !steps.empty?
      check_testflight_steps(steps) if path == CI && release
      steps.each do |step|
        mapping(step)
        action = step["uses"]
        raise ArgumentError, "unpinned action" if action && !(action.is_a?(String) && PIN.match?(action))
        run = [step["run"], step.dig("with", "script")].compact.join("\n").lines.reject { |line| line.lstrip.start_with?("#") }.join
        raise ArgumentError, "merge bypass" if run.match?(%r{(?:--admin\b|mergePullRequest\b|git\s+push\b|/pulls/[^/\s]+/merge\b)}i)
        next unless privileged || events.key?("workflow_run") || path == CONTROLLER
        uses = action.to_s.downcase.split("@").first
        options = mapping(step.fetch("with", {}))
        raise ArgumentError, "untrusted shell" if step.key?("shell") && !["bash", "sh", "python3 -I {0}"].include?(step["shell"])
        if uses
          trusted_actions = ["actions/checkout"]
          trusted_actions << APP_TOKEN if scope == "factory-write"
          trusted_actions += %w[actions/upload-artifact actions/download-artifact] if path == BUILDER && id != "open" # No file of the agent near the App key.
          trusted_actions += %w[actions/github-script] if path == BUILDER && id == "build"
          trusted_actions += %w[github/gh-aw/actions/setup actions/download-artifact actions/upload-artifact actions/setup-node actions/github-script] if planner
          raise ArgumentError, "action with credentials" unless scope != "factory-assign" && trusted_actions.include?(uses)
        end
        if uses == "actions/checkout"
          refs = ["main", "refs/heads/main"]
          refs << "${{ github.workflow_sha }}" unless branch_event || path == CONTROLLER
          refs << "${{ github.sha }}" if release
          refs << TESTFLIGHT_REF if release && path == CI
          refs = ["${{ github.sha }}"] if path == SUPABASE
          refs.concat([nil, "${{ github.sha }}"]) if planner && env == "factory"
          # gh-aw may narrow its config checkout (sparse); that never changes the ref.
          lean = [CONTROLLER, PROJECT, EXTERNAL].include?(path) && !allowed.include?("FACTORY_PRIVACY_DENYLIST") &&
            options.slice(*LEAN.keys) == LEAN && !options.key?("fetch-depth")
          keys = %w[ref persist-credentials fetch-depth path] + (planner || lean ? LEAN.keys : [])
          raise ArgumentError, "untrusted checkout" unless refs.include?(options["ref"]) &&
            options["persist-credentials"] == false && (options.keys - keys).empty?
        elsif uses == "actions/download-artifact"
          # Compiled gh-aw passes files between jobs of this protected planner run only. The Mac builder's `brief` checks
          # that `resume` is one of its own runs; the push job takes this run's result only.
          keys = %w[name pattern path merge-multiple] + (path == BUILDER && id == "build" ? %w[run-id github-token] : [])
          raise ArgumentError, "untrusted artifact" unless (planner || path == BUILDER) && (options.keys - keys).empty?
        end
        raise ArgumentError, "cache with credentials" if uses&.match?(%r{(?:^|/)(?:cache|cache-[^/]+)(?:/|$)}) ||
          options.any? { |k, v| k.to_s.match?(/\A(?:cache|package-manager-cache)\z/) && v != false }
        raise ArgumentError, "untrusted source" if run.match?(%r{\bgh\s+(?:pr\s+checkout|repo\s+clone|run\s+download|cache)\b|
          \bgit\b[^\n;&|]*\s(?:fetch|clone|checkout|switch|pull)\b|refs/pull/|
          \$\{\{|/(?:zipball|tarball|actions/artifacts)(?:/|\b)}ix) || (scope && run.match?(/\b(?:curl|wget)\b/i))
        keys = allowed.grep(/_PRIVATE_KEY\z/)
        if !(secrets(step) & keys).empty?
          raise ArgumentError, "App key exposed" unless uses == APP_TOKEN &&
            options["private-key"] == "${{ secrets.#{keys.fetch(0)} }}" &&
            (secrets(step.merge("with" => options.except("private-key"))) & keys).empty?
          ceiling = path == BUILDER ? %w[pull-requests] : %w[contents pull-requests workflows checks statuses]
          # Canary ideas and privacy reverts must come from the App so workflows wake (#153).
          ceiling += %w[issues] if path == CONTROLLER && %w[autonomy privacy-revert].include?(id)
          # Owner 2026-12-22 (ADR 0021): Project sync = repository reads plus org Projects write, nothing else.
          if path == PROJECT && id == "sync"
            ceiling = %w[actions issues pull-requests organization-projects]
            raise ArgumentError, "App token scope" unless options["permission-organization-projects"] == "write" &&
              %w[actions issues pull-requests].all? { |k| [nil, "read"].include?(options["permission-#{k}"]) }
          end
          raise ArgumentError, "App token scope" unless
            options["client-id"] == "${{ vars.FACTORY_APP_CLIENT_ID }}" &&
            (options.keys - %w[client-id private-key owner repositories] - ceiling.map { |k| "permission-#{k}" }).empty? &&
            options.keys.any? { |k| k.start_with?("permission-") } &&
            # The action drops an empty scope. With none left, the token gets everything the App may do.
            (path != BUILDER || options["permission-pull-requests"] == "write") &&
            options["owner"] == "${{ github.repository_owner }}" && options["repositories"] == "${{ github.event.repository.name || '!' }}" &&
            %w[checks statuses].all? { |k| [nil, "read"].include?(options["permission-#{k}"]) }
        end
      end
    end
    []
  rescue ArgumentError, KeyError, TypeError, Psych::Exception => e
    ["#{path}: #{e.class == ArgumentError ? e.message : 'invalid workflow'}"]
  end

  def self.errors(workflows, trusted)
    raise ArgumentError unless trusted.is_a?(Array) && workflows.key?(CI)
    workflows.flat_map { |path, text| validate(path, text, trusted) }
  end
end

