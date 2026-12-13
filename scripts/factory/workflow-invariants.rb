#!/usr/bin/env ruby
# frozen_string_literal: true

require "digest"
require "json"
require "open3"
require "yaml"

module FactoryWorkflowInvariants
  CONTROL_PLANE = %r{\A(?:CODEOWNERS\z|\.gitleaks[^/]*\z|\.swiftlint[^/]*\z|(?:[^/]+/)*factory\.(?:json|ya?ml)\z|config/factory/|scripts/|\.github/|tests/(?:workflow_invariants_test\.rb|factory_fixtures\.py|test_(?:agent_checks|assignment_isolation|auto_merge_workflow|canary_probe|capability_probes|ci_concurrency|command_acks|control_failures|decision_reactions|decisions|factory_assignment|diff_inventory|grant|guardrail_report|major_session|merge_candidate|metrics|planner|privacy|repo_settings|retro|runner_recovery|session_recovery|smoke[^/]*|sweep_transport|tick|tick_workflow|trusted_[^/]+|watchdog|watchdog_nudge)\.py)\z)}i.freeze
  REQUIRED_JOBS = { ".github/workflows/ci.yml" => %w[ci-core], ".github/workflows/ci-ios.yml" => %w[ci-ios] }.freeze
  CI_CONCURRENCY = {
    "group" => "${{ github.workflow }}-${{ github.ref }}-${{ github.event_name == 'pull_request' && 'pr' || github.run_id }}",
    "cancel-in-progress" => "${{ github.event_name == 'pull_request' }}"
  }.freeze
  WRITE_JOBS = {
    ".github/workflows/factory-auto-merge.yml" => "enable",
    ".github/workflows/factory-watchdog.yml" => "update_behind"
  }.freeze
  MAIN = "github.ref == 'refs/heads/main'"
  SMOKE = ".github/workflows/factory-smoke.yml"
  FACTORY_WORKFLOW = %r{\A\.github/workflows/factory-[^/]*\.ya?ml\z}
  TICK = ".github/workflows/factory-tick.yml"
  TICK_WORKERS = {
    "watchdog" => { "actions" => "write", "checks" => "read", "contents" => "read",
      "issues" => "write", "pull-requests" => "read", "statuses" => "read" },
    "decisions" => { "actions" => "write", "contents" => "read", "issues" => "write" },
    "assign" => { "actions" => "read", "checks" => "read", "contents" => "read",
      "issues" => "write", "pull-requests" => "read" },
    "dependabot" => { "contents" => "read", "issues" => "write", "pull-requests" => "write" },
    "retro" => { "actions" => "read", "checks" => "read", "contents" => "read",
      "issues" => "write", "pull-requests" => "read" }
  }.freeze
  WORKER_PATHS = TICK_WORKERS.keys.to_h { |name| [".github/workflows/factory-#{name}.yml", name] }.freeze
  # Names, never repository copies. The receiving job binds the verified
  # environment; inheritance or forwarding to a different name is forbidden.
  WORKER_SECRETS = {
    "watchdog" => %w[FACTORY_APP_PRIVATE_KEY GH_AW_AGENT_TOKEN],
    "assign" => %w[GH_AW_AGENT_TOKEN], "auto-merge" => %w[FACTORY_APP_PRIVATE_KEY]
  }.freeze
  SECRET_ENVIRONMENTS = { "FACTORY_APP_PRIVATE_KEY" => "factory-write", "GH_AW_AGENT_TOKEN" => "factory-assign" }.freeze
  TICK_MAIN = "#{MAIN} && github.event_name != 'pull_request'"
  TICK_GUARD = "#{TICK_MAIN} && github.event.workflow_run.display_title != 'Factory smoke probe'"
  SLOT_SIGNAL = ".github/workflows/factory-slot-signal.yml"
  WAKEUP_NAMES = {
    ".github/workflows/ci.yml" => "CI", ".github/workflows/ci-ios.yml" => "CI iOS",
    ".github/workflows/factory-planner.lock.yml" => "Factory Planner", SLOT_SIGNAL => "Factory slot signal"
  }.freeze
  TICK_EVENTS = {
    "workflow_run" => { "workflows" => WAKEUP_NAMES.values, "types" => ["completed"] },
    "issues" => { "types" => %w[opened labeled closed assigned unassigned] },
    "issue_comment" => { "types" => %w[created edited deleted] },
    "pull_request" => { "types" => ["closed"] },
    "schedule" => [{ "cron" => "7,37 * * * *" }, { "cron" => "23 4 * * *" }]
  }.freeze
  LANE = { "group" => "${{ inputs.dry_run && format('factory-watchdog-smoke-{0}', github.run_id) || 'factory-watchdog' }}",
    "cancel-in-progress" => false }.freeze
  WORKER_JOBS = {
    "watchdog" => %w[watchdog prepare elect arm record update_behind release_unused nudge],
    "decisions" => %w[remind], "assign" => %w[models assign],
    "dependabot" => %w[triage], "retro" => %w[metrics], "auto-merge" => %w[enable]
  }.freeze
  REMOTE_WORKER = %r{\A[^/@\s]+/[^/@\s]+/\.github/workflows/factory-(?:#{WORKER_JOBS.keys.join("|")})\.ya?ml@}i.freeze
  # Review both sides of each disjunction: tick input cannot bypass main,
  # native events cannot gain authority through a missing/false input.
  WORKER_ENTRY_GUARDS = {
    "decisions" => "22952c4fb8003f90bd55a4677a2e3be23264792052564980fbde9adfc3330129",
    "assign" => "b0f7b715c191fb031893a9fbf1871d2be56cc6d44a21d34b0ac45485d0f5c4fb",
    "dependabot" => "c8061df27114f52e554498e32680caff4de0fbe2e846d773d48006f31a894184",
    "retro" => "fdde3a3b9467c74b6a4504174a1f8cb867c97d179aae26c323b59361a6d6e9e9"
  }.freeze
  REQUIRED_WORKFLOWS = (WAKEUP_NAMES.keys + [TICK] + WORKER_JOBS.keys.map { |name| ".github/workflows/factory-#{name}.yml" }).freeze
  # These are the only inline steps in the tick workflow. Review checkout,
  # untrusted input handling and self-dispatch along with their authority.
  TICK_STEP_DIGESTS = {
    "inventory" => "92af9af6dbfcb03e486fef1baf7c82caf003eec9b2e5b2f44fad10ad55afa771",
    "restart" => "f74a4b2b2163e09ab5f20e3cb081cc993873dc4119249acad8434b5064a90b6a"
  }.freeze
  MERGE_TICK = "#{MAIN} && (inputs.tick == true || (!inputs.probe_pr && github.event_name == 'workflow_dispatch'))"
  DASHBOARD = ".github/workflows/factory-dashboard.yml"
  # Review both jobs together: Pages publishes the build's artifact. Workflow-level
  # defaults, triggers, or an extra job could otherwise bypass the privacy step.
  DASHBOARD_DIGEST = "6cc9eb23a79d50346404ab7177069eac8fa5723a31ac31a9cc7502fceeb3b88e"
  # A manual probe may mint the writer token only in the reviewed read path.
  MERGE_PROBE_DIGEST = "14747ae38e2a0e247dc6e6d2e531c45fd200eb3db26320b2bb36628b7df3574d"
  # Recovery trusts outputs and code from the other main-only jobs; pin them too.
  SMOKE_DIGEST = "04e19c6ea1cc988c80ca84a7b635a95a4bdd10d6266a3b8375d1ec24f4c77627"
  CHECKS = ".github/workflows/factory-trusted-checks.yml"
  CHECKS_DIGEST = "051f8018f90191b6ef74a2a1ce35a825d27fa61c4c5912da1cb54dd2d9f79c3a"
  # Review the entire inline job, including its inputs and entry conditions.
  ASSIGNMENT_JOBS = {
    [".github/workflows/factory-assign.yml", "assign"] => "db88a0bf3b3c442e18655773b82f3da8bcea347ff669fdc7b524776f6915ef96",
    [".github/workflows/factory-canary.yml", "hashes"] => "fb8f7807cf06b2f204c4d038ebc6d89554d566c4b1acbac5f44df61f3cd26be5",
    [".github/workflows/factory-watchdog.yml", "nudge"] => "780a9f78e311c40339aaba61d21d1043107f24fe61fd1988dc5c93b16c0d6920"
  }.freeze
  TOKEN_ACTION = "actions/create-github-app-token@f418cff399f7aef4c2f0ad47e25ca7a6abbdd6fc"
  UNTRUSTED_SOURCE = %r{
    \$\{\{ | refs/pull/ | \b(?:curl|wget)\b |
    \bgh\s+(?:pr\s+checkout|repo\s+clone|run\s+download)\b |
    \bgit\b[^\n;&|]*\s(?:fetch|clone|checkout|switch|pull)\b
  }ix.freeze
  TOKEN_INPUTS = {
    "private-key" => "${{ secrets.FACTORY_APP_PRIVATE_KEY }}",
    "client-id" => "${{ vars.FACTORY_APP_CLIENT_ID }}",
    "owner" => "${{ github.repository_owner }}",
    "repositories" => "${{ github.event.repository.name || '!' }}",
    "permission-contents" => "write",
    "permission-pull-requests" => "write",
    "permission-workflows" => "write"
  }.freeze
  CHECK_TOKEN_STEP = {
    "id" => "issuer", "uses" => TOKEN_ACTION,
    "with" => {
      "client-id" => "${{ vars.FACTORY_CHECKS_APP_CLIENT_ID }}",
      "private-key" => "${{ secrets.FACTORY_CHECKS_APP_PRIVATE_KEY }}",
      "permission-checks" => "${{ inputs.dry_run && 'read' || 'write' }}"
    }
  }.freeze
  LEVELS = { "none" => 0, "read" => 1, "write" => 2 }.freeze

  def self.control_plane?(paths)
    paths.any? { |path| CONTROL_PLANE.match?(path) }
  end

  def self.parse(text)
    stream = Psych.parse_stream(text)
    raise ArgumentError, "expected one workflow document" unless stream.children.size == 1
    stream.each do |node|
      next unless node.is_a?(Psych::Nodes::Mapping)

      names = node.children.each_slice(2).map do |key, _|
        raise ArgumentError, "invalid mapping key" unless key.is_a?(Psych::Nodes::Scalar)

        key.value.downcase
      end
      raise ArgumentError, "ambiguous mapping keys" if names.uniq != names || names.include?("<<")
    end
    value = YAML.safe_load(text, aliases: false)
    raise ArgumentError, "workflow must be a mapping" unless value.is_a?(Hash)

    value
  end

  def self.permissions(value)
    raise ArgumentError, "permissions must be an explicit mapping" unless value.is_a?(Hash)

    value.each_with_object({}) do |(key, level), result|
      raise ArgumentError, "invalid permission" unless key.is_a?(String) && LEVELS.key?(level)

      result[key] = LEVELS.fetch(level)
    end
  end

  def self.secret_reference?(value, implicit: false, &forbidden)
    case value
    when String
      expressions = implicit ? [value] : value.scan(/\$\{\{((?:'(?:''|[^'])*'|[^'}]|\}(?!\}))*+)\}\}/m).flatten
      expressions.any? do |expression|
        expression.scan(/\bsecrets\b(?:\s*\.\s*([a-z_][a-z0-9_]*))?/i).any? { |(name)| forbidden.nil? || forbidden.call(name) }
      end
    when Hash
      value.any? { |key, entry| secret_reference?(key, &forbidden) || secret_reference?(entry, implicit: key == "if", &forbidden) }
    when Array
      value.any? { |entry| secret_reference?(entry, &forbidden) }
    else
      false
    end
  end

  def self.sorted(value)
    case value
    when Hash then value.sort_by { |key, _| key.to_s }.to_h.transform_values { |v| sorted(v) }
    when Array then value.map { |v| sorted(v) }
    else value
    end
  end

  def self.digest(value)
    Digest::SHA256.hexdigest(JSON.generate(sorted(value), ascii_only: true))
  end

  def self.smoke_inventory_errors(paths, smoke_text)
    return ["#{SMOKE}: required workflow missing"] unless smoke_text

    env = parse(smoke_text)["env"]
    inventory = env["SMOKE_WORKFLOWS"] if env.is_a?(Hash)
    expected = paths.grep(FACTORY_WORKFLOW).map { |path| File.basename(path) }
    return [] if inventory.is_a?(String) && inventory.lines(chomp: true).sort == expected.sort &&
      expected.all? { |name| name.match?(/\Afactory-[A-Za-z0-9._-]+\.ya?ml\z/) }

    ["#{SMOKE}: smoke inventory must name every runnable factory workflow exactly once"]
  end

  def self.dry_run_input?(events)
    return false unless events.is_a?(Hash) && (dispatch = events["workflow_dispatch"]).is_a?(Hash)
    return false unless dispatch["inputs"].is_a?(Hash) && (input = dispatch["inputs"]["dry_run"]).is_a?(Hash)

    input["type"] == "boolean" && input.fetch("required", false) == false &&
      [false, true].include?(input.fetch("default", false)) && (input.keys - %w[type required description default]).empty?
  end

  def self.dry_run_only_dispatch?(events)
    dry_run_input?(events) && events["workflow_dispatch"].keys == ["inputs"] &&
      events.dig("workflow_dispatch", "inputs").keys == ["dry_run"]
  end

  def self.named_secrets(worker)
    names = WORKER_SECRETS.fetch(worker, [])
    names.empty? ? {} : { "secrets" => names.to_h { |key| [key, "${{ secrets.#{key} }}"] } }
  end

  def self.tick_call?(path, name, job)
    inputs = { "tick" => true, "dry_run" => "${{ inputs.dry_run == true }}" }
    fields = { "if" => TICK_GUARD, "with" => inputs }
    if name == "assign"
      fields = { "needs" => "watchdog", "if" => "${{ !cancelled() && #{TICK_GUARD} }}",
        "with" => inputs.merge("recovery_clear" => "${{ needs.watchdog.outputs.recovery_clear == 'true' && github.run_attempt == 1 }}") }
    end
    path == TICK && TICK_WORKERS.key?(name) && job == {
      "uses" => "./.github/workflows/factory-#{name}.yml", "permissions" => TICK_WORKERS[name]
    }.merge(named_secrets(name)).merge(fields)
  end

  def self.tick_control?(name, job)
    fields = case name
    when "inventory"
      return false unless Array(job["needs"]).sort == TICK_WORKERS.keys.sort
      { "needs" => job["needs"], "concurrency" => LANE, "if" => "${{ !cancelled() && #{TICK_GUARD} }}",
        "permissions" => { "contents" => "read", "issues" => "write", "pull-requests" => "read" },
        "outputs" => { "pending" => "${{ steps.state.outputs.pending }}" }, "timeout-minutes" => 10 }
    when "restart"
      { "needs" => "inventory", "if" => "${{ !cancelled() && #{TICK_GUARD} && !inputs.dry_run && needs.inventory.outputs.pending != 'false' }}",
        "permissions" => { "actions" => "write" }, "timeout-minutes" => 8 }
    else return false
    end
    job.except("steps") == fields.merge("runs-on" => "ubuntu-24.04") && digest(job["steps"]) == TICK_STEP_DIGESTS[name]
  end

  def self.worker_call?(worker, events)
    return false unless events.is_a?(Hash) && events["workflow_call"].is_a?(Hash)
    if %w[assign decisions].include?(worker)
      return false unless events.keys.sort == %w[workflow_call workflow_dispatch] && dry_run_only_dispatch?(events)
    end

    call = events["workflow_call"]
    inputs = call["inputs"]
    manual = events["workflow_dispatch"]
    declarations = WORKER_SECRETS.fetch(worker, []).to_h { |name| [name, { "required" => true }] }
    return false unless inputs.is_a?(Hash) && (call.keys - %w[inputs outputs secrets]).empty? &&
      call.fetch("secrets", {}) == declarations
    if manual.is_a?(Hash)
      native_inputs = manual.fetch("inputs", {})
      return false unless native_inputs.is_a?(Hash) && native_inputs.keys.none? { |key| key.to_s.casecmp?("tick") }
    end
    expected = if worker == "auto-merge"
      %w[phase candidate head base].to_h do |name|
        [name, name == "phase" ? { "type" => "string", "required" => true } : { "type" => "string" }]
      end
    else
      { "tick" => { "type" => "boolean", "required" => true } }
    end
    expected["recovery_clear"] = { "type" => "boolean", "default" => false } if %w[assign auto-merge].include?(worker)
    expected["dry_run"] = { "type" => "boolean", "default" => false }
    inputs.transform_values { |v| v.is_a?(Hash) && v.except("description") } == expected
  end

  def self.token_step?(step, job_name)
    return false unless step.is_a?(Hash)

    inputs = TOKEN_INPUTS
    inputs = inputs.merge("permission-checks" => "read", "permission-statuses" => "read") if job_name == "enable"
    keys = %w[name id uses with continue-on-error]
    if job_name == "update_behind" && step["id"] == "app-token-retry"
      return false unless step["if"] == "steps.app-token.outputs.token == ''"
      keys << "if"
    else
      return false unless step["id"] == "app-token"
    end
    step["uses"] == TOKEN_ACTION &&
      step["with"] == inputs && step.fetch("continue-on-error", false) == (job_name == "update_behind") &&
      (step.keys - keys).empty? && !secret_reference?(step["name"])
  end

  # Local reusable calls run the caller's revision. Only tick and watchdog
  # have reviewed edges; never allow arbitrary local or symbolic references.
  def self.merge_phase_call?(path, name, job)
    return false unless path == ".github/workflows/factory-watchdog.yml" &&
      job["uses"] == "./.github/workflows/factory-auto-merge.yml"

    fields = case name
    when "prepare"
      { "needs" => "watchdog", "if" => "${{ !cancelled() && needs.watchdog.outputs.tick == 'true' && github.run_attempt == 1 }}",
        "with" => { "phase" => name, "recovery_clear" => "${{ needs.watchdog.outputs.recovery_clear == 'true' }}" } }
    when "arm"
      inputs = %w[candidate head base].to_h { |key| [key, "${{ needs.elect.outputs.#{key} }}"] }
      { "needs" => "elect", "if" => "needs.elect.outputs.valid == 'true' && github.run_attempt == 1", "with" => inputs.merge("phase" => name) }
    else return false
    end
    fields["with"]["dry_run"] = "${{ inputs.dry_run == true }}"
    job == fields.merge(named_secrets("auto-merge")).merge("uses" => "./.github/workflows/factory-auto-merge.yml",
      "permissions" => { "actions" => "write", "issues" => "write", "contents" => "read" })
  end

  def self.write_job_errors(path, name, workflow, job, steps)
    errors = []
    events = workflow.fetch("on", workflow[true])
    triggers = events.is_a?(Hash) ? events.keys : Array(events)
    if name == "update_behind"
      trusted = events.is_a?(Hash) && triggers.sort == %w[schedule workflow_call workflow_dispatch] &&
        events["schedule"] == [{ "cron" => "17 4 * * *" }]
      guard = "#{MERGE_TICK} && needs.elect.outputs.update == 'true' && github.run_attempt == 1 && needs.record.outputs.recorded == 'true'"
      errors << "#{path}: branch update requires recorded handoff" unless Array(job["needs"]).sort == %w[elect record]
      errors << "#{path}: merge ticks must be serialized" unless workflow["concurrency"] == LANE
    else
      trusted = events.is_a?(Hash) && triggers.sort == %w[workflow_call workflow_dispatch] && dry_run_only_dispatch?(events)
      guard = "#{MAIN} && !inputs.dry_run && github.run_attempt == 1 && (inputs.phase == 'prepare' || inputs.phase == 'arm')"
      if digest(workflow) == MERGE_PROBE_DIGEST
        guard = "#{MAIN} && github.run_attempt == 1 && (inputs.phase == 'prepare' || inputs.phase == 'arm' || inputs.dry_run)"
      end
    end
    errors << "#{path}: untrusted factory-write trigger" unless trusted
    errors << "#{path}: untrusted factory-write condition" unless [guard, "${{ #{guard} }}"].include?(job["if"])
    token_steps, other_steps = steps.partition { |step| token_step?(step, name) }
    ids = name == "update_behind" ? %w[app-token app-token-retry] : %w[app-token]
    errors << "#{path}: unexpected App token steps" unless token_steps.map { |s| s["id"] } == ids
    errors << "#{path}: unexpected factory-write secret reference" if secret_reference?(job.merge("steps" => other_steps))
    other_steps.each do |step|
      next unless step.is_a?(Hash)

      if step.key?("uses")
        checkout = name == "update_behind" && step["uses"].to_s.match?(/\Aactions\/checkout@[0-9a-f]{40}\z/) &&
          step["with"] == { "ref" => "main", "persist-credentials" => false }
        errors << "#{path}: untrusted factory-write action or checkout" unless checkout
      elsif UNTRUSTED_SOURCE.match?(step["run"].to_s)
        errors << "#{path}: fetching or executing PR code is forbidden"
      end
    end
    errors
  end

  def self.target_event?(workflow)
    events = workflow.fetch("on", workflow[true])
    case events
    when String then events == "pull_request_target"
    when Array then events.include?("pull_request_target")
    when Hash then events.key?("pull_request_target")
    else false
    end
  end

  def self.untrusted_branch?(workflow)
    events = workflow.fetch("on", workflow[true])
    return %w[pull_request push merge_group].include?(events) if events.is_a?(String)
    return !(events & %w[pull_request push merge_group]).empty? if events.is_a?(Array)
    raise ArgumentError, "invalid workflow events" unless events.is_a?(Hash)

    push = events["push"]
    main_only = push.is_a?(Hash) && push["branches"] == ["main"] &&
      (push.keys - %w[branches paths paths-ignore]).empty?
    events.key?("pull_request") || events.key?("merge_group") || (events.key?("push") && !main_only)
  end

  def self.check_keys(mapping, fields)
    raise ArgumentError, "expected mapping" unless mapping.is_a?(Hash)
    raise ArgumentError, "ambiguous workflow keys" if mapping.keys.any? do |key|
      key.is_a?(String) && fields.include?(key.downcase) && key != key.downcase
    end
  end

  def self.workflow_run_event?(workflow)
    events = workflow.fetch("on", workflow[true])
    events == "workflow_run" ||
      (events.is_a?(Array) && events.include?("workflow_run")) ||
      (events.is_a?(Hash) && events.key?("workflow_run"))
  end

  def self.workflow_run_only?(events)
    events == "workflow_run" || events == ["workflow_run"] ||
      (events.is_a?(Hash) && events.keys == ["workflow_run"])
  end

  def self.preserves_preflight?(workflow, original)
    core = workflow.dig("jobs", "ci-core")
    base_core = original.dig("jobs", "ci-core")
    return false unless core.is_a?(Hash) && base_core.is_a?(Hash) && core["steps"].is_a?(Array)

    # Execution settings can suppress the guard even when its script stays intact.
    execution = %w[needs runs-on container services strategy defaults env]
    workflow.slice("defaults", "env") == original.slice("defaults", "env") &&
      workflow.dig("jobs", "ci-preflight") == original.dig("jobs", "ci-preflight") &&
      core.slice(*execution) == base_core.slice(*execution) &&
      core["steps"].first == base_core.fetch("steps").first
  end

  def self.validate(path, text, base_text, trusted_environments)
    workflow = parse(text)
    check_keys(workflow, %w[on jobs permissions defaults env concurrency])
    events = workflow.fetch("on", workflow[true])
    check_keys(events, %w[pull_request pull_request_target merge_group workflow_run workflow_call workflow_dispatch schedule issue_comment issues push]) if events.is_a?(Hash)
    raise ArgumentError, "ambiguous workflow events" if workflow.key?("on") && workflow.key?(true)
    errors = []
    if FACTORY_WORKFLOW.match?(path) && !dry_run_input?(events)
      errors << "#{path}: workflow_dispatch must declare an optional boolean dry_run input"
    end
    if WAKEUP_NAMES.key?(path) && workflow["name"] != WAKEUP_NAMES[path]
      errors << "#{path}: a tick completion source was renamed"
    end
    if path == SLOT_SIGNAL
      pr = events.is_a?(Hash) && events["pull_request"]
      errors << "#{path}: preserve the protected wakeup for all PR closes" unless
        pr.is_a?(Hash) && pr.keys == ["types"] && Array(pr["types"]).include?("closed")
    end
    if path == DASHBOARD && Digest::SHA256.hexdigest(JSON.generate(sorted(workflow), ascii_only: true)) != DASHBOARD_DIGEST
      errors << "#{path}: unreviewed dashboard build or deployment"
    end
    reviewed_smoke = path == SMOKE && Digest::SHA256.hexdigest(text) == SMOKE_DIGEST
    errors << "#{path}: unreviewed smoke recovery workflow" if path == SMOKE && !reviewed_smoke
    reviewed_checks = path == CHECKS && Digest::SHA256.hexdigest(text) == CHECKS_DIGEST
    errors << "#{path}: unreviewed check issuer workflow" if path == CHECKS && !reviewed_checks
    errors << "#{path}: pull_request_target is forbidden" if target_event?(workflow)
    root_permissions = permissions(workflow["permissions"])
    errors << "#{path}: top-level permissions must be empty" unless root_permissions.empty?

    jobs = workflow["jobs"]
    raise ArgumentError, "jobs must be a nonempty mapping" unless jobs.is_a?(Hash) && !jobs.empty?

    if path == TICK
      tick_events = dry_run_only_dispatch?(events) && events.except("workflow_dispatch") == TICK_EVENTS
      errors << "#{path}: preserve protected wakeups" unless tick_events
      group = "${{ (inputs.dry_run || github.event.workflow_run.display_title == 'Factory smoke probe') && " \
        "format('factory-tick-smoke-{0}', github.run_id) || #{TICK_MAIN} && 'factory-tick' || 'factory-tick-signal' }}"
      errors << "#{path}: serialize protected sweeps separately from signals" unless
        workflow["concurrency"] == { "group" => group, "cancel-in-progress" => false }
      errors << "#{path}: unexpected tick workflow defaults" unless
        (workflow.keys - ["on", true, "name", "permissions", "concurrency", "jobs"]).empty?
      errors << "#{path}: missing or extra tick job" unless jobs.keys.sort == (TICK_WORKERS.keys + TICK_STEP_DIGESTS.keys).sort
    end

    worker = WORKER_PATHS[path]
    worker ||= "auto-merge" if path == ".github/workflows/factory-auto-merge.yml"
    if worker
      errors << "#{path}: missing sweep job" unless (WORKER_JOBS.fetch(worker) - jobs.keys).empty?
      errors << "#{path}: preserve the reusable entry point" unless worker_call?(worker, events)
    end
    if REQUIRED_JOBS.key?(path)
      errors << "#{path}: required CI must run on every merge group check request" unless
        events.is_a?(Hash) && events["merge_group"] == { "types" => ["checks_requested"] }
      errors << "#{path}: preserve separate queue runs and PR-only cancellation" unless workflow["concurrency"] == CI_CONCURRENCY
      if base_text
        original = parse(base_text)
        if path == ".github/workflows/ci.yml" && original.fetch("jobs").key?("ci-preflight") && !preserves_preflight?(workflow, original)
          errors << "#{path}: preserve protected preflight and its prerequisite success guard"
        end
        base_events = original.fetch("on", original[true])
        if base_events.is_a?(Hash) && base_events.key?("pull_request")
          errors << "#{path}: preserve required pull request trigger" unless
            events.is_a?(Hash) && events.key?("pull_request") && events["pull_request"] == base_events["pull_request"]
        end
      end
    end

    REQUIRED_JOBS.fetch(path, []).each do |name|
      errors << "#{path}: required job missing" unless jobs.key?(name)
    end
    errors << "#{path}: top-level secret reference" if secret_reference?(workflow.reject { |key, _| key == "jobs" })
    jobs.each do |name, job|
      raise ArgumentError, "job must be a mapping" unless job.is_a?(Hash)
      check_keys(job, %w[name if needs continue-on-error steps permissions secrets environment uses runs-on container services strategy defaults env concurrency])
      if worker && WORKER_ENTRY_GUARDS.key?(worker) && name == WORKER_JOBS.fetch(worker).first
        errors << "#{path}: sweep entry must accept protected ticks and verified native signals" unless
          !job.key?("needs") && digest(job["if"]) == WORKER_ENTRY_GUARDS[worker]
      end
      if worker == "watchdog"
        if %w[prepare arm].include?(name) && !merge_phase_call?(path, name, job)
          errors << "#{path}: preserve elected #{name} call"
        end
        if name == "watchdog"
          errors << "#{path}: watchdog must accept protected ticks" unless job["if"] == MAIN && !job.key?("needs") &&
            job.dig("outputs", "tick") == "${{ steps.trigger.outputs.tick }}" &&
            Array(job["steps"]).any? { |s| s.is_a?(Hash) && s["id"] == "trigger" &&
              s["if"] == "inputs.tick == true || (!inputs.probe_pr && github.event_name == 'workflow_dispatch')" &&
              s["run"] == "echo 'tick=true' >> \"$GITHUB_OUTPUT\"" }
        end
      end
      if path == ".github/workflows/factory-watchdog.yml" && name == "elect"
        errors << "#{path}: election requires a fresh tick" unless job["if"] == "${{ !inputs.dry_run && github.run_attempt == 1 }}" && job["needs"] == "prepare"
      end
      if path == ".github/workflows/factory-watchdog.yml" && name == "record"
        errors << "#{path}: record only after successful arming on first attempt" unless
          Array(job["needs"]).sort == %w[arm elect] && job["if"] == "needs.elect.outputs.record != '' && github.run_attempt == 1"
      end
      if path == ".github/workflows/factory-watchdog.yml" && name == "release_unused"
        guard = "!cancelled() && github.run_attempt == 1 && needs.elect.outputs.update == 'true' && " \
          "needs.record.result == 'success' && needs.update_behind.outputs.unused == 'true'"
        errors << "#{path}: reservation release requires proof of non-submission on first attempt" unless
          Array(job["needs"]).sort == %w[elect record update_behind] && job["if"] == guard
      end
      if REQUIRED_JOBS.fetch(path, []).include?(name)
        errors << "#{path}: required job renamed or skippable" unless job.fetch("name", name) == name &&
          ((!job.key?("needs") && !job.key?("if")) || ["always()", "${{ always() }}", "!cancelled()", "${{ !cancelled() }}"].include?(job["if"])) &&
          job.fetch("continue-on-error", false) == false && !job.key?("strategy") && !job.key?("concurrency")
      end

      effective = job.key?("permissions") ? permissions(job["permissions"]) : root_permissions
      if TICK_WORKERS.key?(worker)
        ceiling = permissions(TICK_WORKERS.fetch(worker))
        errors << "#{path}: worker exceeds its tick caller's permissions" if effective.any? { |k, v| v > ceiling.fetch(k, 0) }
      end
      if path == ".github/workflows/factory-watchdog.yml" && name == "elect" && effective.value?(2)
        errors << "#{path}: election must be read-only"
      end
      errors << "#{path}: CI jobs must not have write permissions" if REQUIRED_JOBS.key?(path) && effective.value?(2)
      tick_call = tick_call?(path, name, job)
      phase_call = merge_phase_call?(path, name, job)
      reviewed_tick = path == TICK && tick_events && (tick_call || tick_control?(name, job))
      errors << "#{path}: unreviewed tick job #{name}" if path == TICK && !reviewed_tick
      # Only exact, reviewed local calls can forward environment secret names.
      # All other jobs retain every secret check below, including their steps.
      inspected = job
      if phase_call || (reviewed_tick && tick_call)
        bindings = WORKER_SECRETS.fetch(phase_call ? "auto-merge" : name, []).map { |key| SECRET_ENVIRONMENTS.fetch(key) }
        errors << "#{path}: unverified reusable secret environment" unless (bindings - trusted_environments).empty?
        inspected = job.except("secrets")
      end
      if untrusted_branch?(workflow) && !reviewed_tick && (effective.value?(2) || secret_reference?(job))
        errors << "#{path}: untrusted branches must not receive secrets or write permissions"
      end
      errors << "#{path}: inherited reusable-workflow secrets are forbidden" if job["secrets"] == "inherit"
      environment = job["environment"]
      environment = environment["name"] if environment.is_a?(Hash)
      pages_write = effective.any? { |scope, level| scope.casecmp?("pages") && level == LEVELS.fetch("write") }
      if (pages_write || environment.to_s.casecmp?("github-pages")) && !(path == DASHBOARD && name == "deploy")
        errors << "#{path}: Pages deployment is not allowlisted"
      end
      errors << "#{path}: dynamic environment name is forbidden" if environment.to_s.include?("${{")
      write_job = WRITE_JOBS[path] == name
      digest = ASSIGNMENT_JOBS[[path, name]]
      assignment_env = environment.to_s.casecmp?("factory-assign")
      assignment_token = secret_reference?(inspected) { |secret| secret.nil? || secret.casecmp?("GH_AW_AGENT_TOKEN") }
      if digest
        errors << "#{path}: expected verified factory-assign environment" unless
          environment == "factory-assign" && trusted_environments.include?(environment)
        errors << "#{path}: assignment job cannot inherit env or defaults" if workflow.key?("env") || workflow.key?("defaults")
        errors << "#{path}: unreviewed assignment job" unless
          Digest::SHA256.hexdigest(JSON.generate(sorted(job), ascii_only: true)) == digest
      elsif assignment_env || assignment_token
        errors << "#{path}: assignment credential job is not allowlisted"
      end
      if secret_reference?(inspected) && !trusted_environments.include?(environment)
        errors << "#{path}: secret reference outside a verified main-only environment"
      end
      steps = job["steps"] || []
      raise ArgumentError, "steps must be a sequence" unless steps.is_a?(Array)
      steps.each { |step| check_keys(step, %w[uses run with]) }

      if write_job
        errors << "#{path}: branch updates require a read-only workflow token" if name == "update_behind" && effective.value?(2)
        errors << "#{path}: merger workflow token may write issues only" if name == "enable" && effective.except("issues").value?(2)
        errors << "#{path}: expected verified factory-write environment" unless
          environment == "factory-write" && trusted_environments.include?(environment)
        errors.concat(write_job_errors(path, name, workflow, job, steps))
      elsif reviewed_smoke && name == "recover"
        errors << "#{path}: expected verified factory-write environment" unless
          environment == "factory-write" && trusted_environments.include?(environment)
        errors << "#{path}: only the recovery App may write branches or PRs" if effective.except("issues").value?(2)
      else
        monitored = inspected
        if reviewed_checks && name == "publish" && environment == "factory-checks" && steps.count(CHECK_TOKEN_STEP) == 1
          monitored = job.merge("steps" => steps - [CHECK_TOKEN_STEP])
        elsif %w[factory-write factory-checks].include?(environment.to_s.downcase)
          errors << "#{path}: #{environment} job is not allowlisted"
        end
        if secret_reference?(monitored) { |secret| secret.nil? || %w[FACTORY_APP_PRIVATE_KEY FACTORY_CHECKS_APP_PRIVATE_KEY].include?(secret.upcase) }
          errors << "#{path}: private key or dynamic secrets access is forbidden"
        end
      end

      uses = steps.filter_map { |step| step.is_a?(Hash) ? step["uses"] : nil }
      uses << job["uses"] unless phase_call || tick_call
      if REMOTE_WORKER.match?(job["uses"].to_s)
        errors << "#{path}: sweep calls must use reviewed edges at the caller revision"
      end
      uses.compact.each do |action|
        unless action.is_a?(String) && !action.start_with?(".", "docker://") &&
            action.match?(/\A[^@\s]+@[0-9a-f]{40}(?:[0-9a-f]{24})?\z/)
          errors << "#{path}: action is not pinned to a full commit SHA"
        end
        if target_event?(workflow) && action.is_a?(String) && action.start_with?("actions/checkout@")
          errors << "#{path}: checkout is forbidden on pull_request_target"
        end
      end
      if workflow_run_event?(workflow) || worker
        steps.each do |step|
          action = step["uses"].to_s.downcase
          errors << "#{path}: workflow_run must not consume run artifacts" if action.start_with?("actions/download-artifact@")
          next unless action.start_with?("actions/checkout@")

          options = step["with"].is_a?(Hash) ? step["with"] : {}
          check_keys(options, %w[ref repository])
          trusted_ref = ["main", "${{ github.workflow_sha }}"].include?(options["ref"]) ||
            ((workflow_run_only?(events) || reviewed_checks) && options["ref"] == "${{ github.sha }}")
          errors << "#{path}: workflow_run checkout must use protected policy" unless trusted_ref
          errors << "#{path}: workflow_run checkout must use the current repository" if options.key?("repository")
          errors << "#{path}: protected worker checkout must not persist credentials" if worker && options["persist-credentials"] != false
        end
      end
      if target_event?(workflow) || workflow_run_event?(workflow) || worker
        steps.each do |step|
          next unless step.is_a?(Hash) && step.key?("run")

          errors << "#{path}: explicit PR-head fetch is forbidden" if step["run"].to_s.match?(/refs\/pull\/|github\.event\.(?:pull_request\.head|workflow_run\.head_sha)/i)
        end
      end
    end
    errors
  end

  def self.git(*args)
    stdout, _stderr, status = Open3.capture3("git", *args)
    raise ArgumentError, "git inspection failed" unless status.success?

    stdout
  end

  # stdin carries API blobs as data. Never load a file named by the PR.
  def self.overlay
    data = JSON.parse($stdin.read)
    base = git("rev-parse", "HEAD").strip
    return 1 unless data.fetch("base") == base

    tree = git("ls-tree", "-r", "-z", base, "--", ".github/workflows/").split("\0")
    workflows = {}
    tree.each do |entry|
      stat, path = entry.split("\t", 2)
      next unless path.end_with?(".yml", ".yaml")

      mode, type, oid = stat.split
      return 1 unless %w[100644 100755].include?(mode) && type == "blob"

      workflows[path] = git("cat-file", "blob", oid)
    end
    original = workflows.dup
    data.fetch("workflows").each do |change|
      path = change.fetch("path")
      return 1 unless change.fetch("old") == original[path] && change.fetch("new").is_a?(String)

      workflows[path] = change["new"]
    end
    return 1 unless (REQUIRED_WORKFLOWS - workflows.keys).empty?
    return 1 unless smoke_inventory_errors(workflows.keys, workflows[SMOKE]).empty?

    workflows.all? { |path, text| validate(path, text, original[path], data.fetch("environments")).empty? } ? 0 : 1
  end

  def self.main(args)
    return overlay if args == ["--overlay"]

    base, head, *trusted_environments = args
    raise ArgumentError, "expected base and head commit SHAs" unless [base, head].all? { |sha| sha&.match?(/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/) }

    paths = git("diff", "--name-only", "--no-renames", "-z", base, head, "--").split("\0")
    base_workflows = git("ls-tree", "-r", "--name-only", "-z", base, "--", ".github/workflows").split("\0").grep(/\.ya?ml\z/)
    workflows = git("ls-tree", "-r", "--name-only", "-z", head, "--", ".github/workflows").split("\0").grep(/\.ya?ml\z/)
    errors = []
    errors.concat(smoke_inventory_errors(workflows, workflows.include?(SMOKE) ? git("show", "#{head}:#{SMOKE}") : nil))
    (base_workflows - workflows).each { |path| errors << "#{path}: existing workflow removed" }
    REQUIRED_WORKFLOWS.each { |path| errors << "#{path}: required workflow missing" unless workflows.include?(path) }
    workflows.each do |path|
      old = base_workflows.include?(path) ? git("show", "#{base}:#{path}") : nil
      errors.concat(validate(path, git("show", "#{head}:#{path}"), old, trusted_environments))
    end
    puts JSON.generate({ "control_plane" => control_plane?(paths), "errors" => errors })
    errors.empty? ? 0 : 1
  rescue ArgumentError, Psych::Exception
    warn "Unable to evaluate workflow invariants; refusing the change."
    1
  end
end

exit FactoryWorkflowInvariants.main(ARGV) if $PROGRAM_NAME == __FILE__
