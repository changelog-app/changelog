#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"
require "open3"
require "yaml"

module FactoryWorkflowInvariants
  CI = ".github/workflows/ci.yml"
  CONTROLLER = ".github/workflows/factory-controller.yml"
  PLANNER = ".github/workflows/factory-planner.lock.yml"
  PIN = %r{\A[a-z0-9_-]+/[a-z0-9_.-]+(?:/[a-z0-9_-]+)*@[0-9a-f]{40}\z}i
  REQUIRED = %w[ci-core ci-ios].freeze
  MAIN = "github.ref == 'refs/heads/main'"
  PROBE_REF = "${{ inputs.dry_run && github.workflow_sha || 'main' }}"
  APP_TOKEN = "actions/create-github-app-token"
  CHECK_SCOPE = "${{ (inputs.dry_run || github.event_name == 'schedule') && 'read' || 'write' }}"
  CI_GUARDS = [
    "!cancelled()", "always()",
    "!cancelled() && (github.ref != 'refs/heads/main' || (github.event_name != 'workflow_dispatch' && github.event_name != 'schedule'))"
  ].freeze

  # Names only. A matching environment does not grant another job access.
  SECRET_JOBS = {
    "factory-controller.yml" => {
      "assign" => %w[factory-assign GH_AW_AGENT_TOKEN], "repair" => %w[factory-assign GH_AW_AGENT_TOKEN],
      "enable" => %w[factory-write FACTORY_APP_PRIVATE_KEY], "autonomy" => %w[factory-write FACTORY_APP_PRIVATE_KEY],
      "dashboard" => %w[factory FACTORY_PRIVACY_DENYLIST]
    },
    "factory-canary.yml" => { "hashes" => %w[factory-assign GH_AW_AGENT_TOKEN] },
    "factory-smoke.yml" => { "recover" => %w[factory-write FACTORY_APP_PRIVATE_KEY] },
    "factory-trusted-checks.yml" => {
      "smoke_evaluate" => %w[factory FACTORY_PRIVACY_DENYLIST], "evaluate" => %w[factory FACTORY_PRIVACY_DENYLIST],
      "publish" => %w[factory-checks FACTORY_CHECKS_APP_PRIVATE_KEY]
    },
    "factory-planner.lock.yml" => {
      "pre_activation" => %w[factory GITHUB_TOKEN], "deduplicate" => %w[factory COPILOT_GITHUB_TOKEN],
      "detection" => %w[factory COPILOT_GITHUB_TOKEN],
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

  def self.secrets(value, implicit: false)
    case value
    when String
      expressions = implicit ? [value] : value.scan(/\$\{\{((?:'(?:''|[^'])*'|[^'}]|\}(?!\}))*+)\}\}/m).flatten
      expressions.flat_map { |e| e.scan(/\bsecrets\b(?:\s*\.\s*([a-z_]\w*))?/i).flatten.map { |s| s&.upcase } }
    when Hash then value.flat_map { |k, v| secrets(k) + secrets(v, implicit: k == "if") }
    when Array then value.flat_map { |v| secrets(v) }
    else []
    end
  end

  def self.condition(job)
    job["if"].to_s.strip.delete_prefix("${{").delete_suffix("}}").strip
  end

  # Require a top-level conjunct. A nested guard or `guard || true` is not a guard.
  def self.main_only?(job)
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
    depth.zero? && parts.map(&:strip).include?(MAIN)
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
    if path == CI
      raise ArgumentError, "required checks missing or filtered" unless (REQUIRED - jobs.keys).empty? &&
        events.key?("pull_request") && [nil, {}].include?(events["pull_request"]) &&
        events["merge_group"] == { "types" => ["checks_requested"] } && events["push"] == { "branches" => ["main"] }
    end
    planner = path == PLANNER
    dispatch_inputs = events.dig("workflow_dispatch", "inputs")
    probe_ref = path == CONTROLLER && dispatch_inputs.is_a?(Hash) && dispatch_inputs.keys == ["dry_run"] &&
      dispatch_inputs.dig("dry_run", "type") == "boolean"
    raise ArgumentError, "untrusted planner run" if planner && !(events.keys - %w[issues workflow_dispatch]).empty?
    jobs.each do |id, job|
      mapping(job)
      perm = mapping(job.fetch("permissions", {}))
      raise ArgumentError, "invalid permissions" unless (perm.values - %w[none read write]).empty?
      writes = perm.select { |_, v| v == "write" }.keys
      pages = path == CONTROLLER && id == "deploy"
      raise ArgumentError, "workflow token exceeds write ceiling" unless
        (writes - %w[actions issues pull-requests] - (planner || pages ? ["id-token"] : []) - (pages ? ["pages"] : [])).empty?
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
          (pages && env == "github-pages") || ((scope || "factory") == env && trusted.include?(env))
      end
      raise ArgumentError, "secret outside allowlist" unless (secrets(job) - allowed).empty? && secrets(job.except("steps")).empty?
      privileged = env || !writes.empty?
      if privileged
        raise ArgumentError, "untrusted execution environment" unless
          job["runs-on"].to_s.match?(/\Aubuntu-(?:slim|latest|[0-9]{2}\.04)\z/) &&
          (job.keys & %w[container services defaults]).empty? && !workflow.key?("defaults")
      end
      push = events["push"]
      branch_event = events.key?("pull_request") || events.key?("merge_group") ||
        (events.key?("push") && !(push.is_a?(Hash) && push["branches"] == ["main"] && (push.keys - %w[branches paths paths-ignore]).empty?))
      if privileged
        raise ArgumentError, "untrusted privileged trigger" unless
          (events.keys - %w[issues issue_comment workflow_run workflow_dispatch schedule push pull_request]).empty?
        raise ArgumentError, "branch dispatch privileges" if events.key?("workflow_dispatch") && !env && !main_only?(job)
      end
      if privileged && (branch_event || path == CONTROLLER)
        raise ArgumentError, "untrusted branch privileges" unless path == CONTROLLER && main_only?(job) &&
          events["pull_request"] == { "types" => ["closed"] } && !events.key?("merge_group") && !events.key?("push")
      end
      raise ArgumentError, "cache with credentials" if privileged && job.key?("cache-mode") &&
        !(planner && job["cache-mode"] == "read")
      steps = job.fetch("steps")
      raise ArgumentError, "invalid steps" unless steps.is_a?(Array) && !steps.empty?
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
          trusted_actions << APP_TOKEN if %w[factory-checks factory-write].include?(scope)
          trusted_actions += %w[github/gh-aw/actions/setup actions/download-artifact actions/upload-artifact actions/setup-node actions/github-script] if planner
          trusted_actions << "actions/upload-pages-artifact" if path == CONTROLLER && id == "dashboard"
          trusted_actions << "actions/deploy-pages" if pages
          raise ArgumentError, "action with credentials" unless scope != "factory-assign" && trusted_actions.include?(uses)
        end
        if uses == "actions/checkout"
          refs = ["main", "refs/heads/main"]
          refs << "${{ github.workflow_sha }}" unless branch_event || path == CONTROLLER
          refs << PROBE_REF if probe_ref && main_only?(job)
          refs.concat([nil, "${{ github.sha }}"]) if planner && env == "factory"
          raise ArgumentError, "untrusted checkout" unless refs.include?(options["ref"]) &&
            options["persist-credentials"] == false && (options.keys - %w[ref persist-credentials fetch-depth path]).empty?
        elsif uses == "actions/download-artifact"
          # Compiled gh-aw passes files between jobs of this protected planner run only.
          raise ArgumentError, "untrusted artifact" unless planner && (options.keys - %w[name pattern path merge-multiple]).empty?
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
          issuer = scope == "factory-checks"
          ceiling = issuer ? %w[checks] : %w[contents pull-requests workflows checks statuses]
          # Canary ideas must come from the App so the planner wakes (#153).
          ceiling += %w[issues] if path == CONTROLLER && id == "autonomy"
          raise ArgumentError, "App token scope" unless
            options["client-id"] == "${{ vars.#{issuer ? 'FACTORY_CHECKS_APP_CLIENT_ID' : 'FACTORY_APP_CLIENT_ID'} }}" &&
            (options.keys - %w[client-id private-key owner repositories] - ceiling.map { |k| "permission-#{k}" }).empty? &&
            options.keys.any? { |k| k.start_with?("permission-") } &&
            (issuer ? !options.key?("owner") && !options.key?("repositories") && ["read", CHECK_SCOPE].include?(options["permission-checks"]) :
              options["owner"] == "${{ github.repository_owner }}" && options["repositories"] == "${{ github.event.repository.name || '!' }}" &&
                %w[checks statuses].all? { |k| [nil, "read"].include?(options["permission-#{k}"]) })
        end
      end
    end
    []
  rescue ArgumentError, KeyError, TypeError, Psych::Exception => e
    ["#{path}: #{e.class == ArgumentError ? e.message : 'invalid workflow'}"]
  end

  def self.git(*args)
    result, _, status = Open3.capture3("git", *args)
    raise ArgumentError unless status.success?
    result
  end

  def self.tree(sha)
    git("ls-tree", "-r", "-z", sha, "--", ".github/workflows").split("\0").filter_map do |entry|
      stat, path = entry.split("\t", 2)
      next unless path.end_with?(".yml", ".yaml")
      mode, type, oid = stat.split
      raise ArgumentError unless %w[100644 100755].include?(mode) && type == "blob"
      [path, git("cat-file", "blob", oid)]
    end.to_h
  end

  def self.errors(workflows, trusted)
    raise ArgumentError unless trusted.is_a?(Array) && workflows.key?(CI)
    workflows.flat_map { |path, text| validate(path, text, trusted) }
  end

  # Overlay API blobs as data onto protected HEAD. Never run PR code.
  def self.main(args)
    if args == ["--overlay"]
      data = JSON.parse($stdin.read)
      base = git("rev-parse", "HEAD").strip
      return 1 unless data.fetch("base") == base
      workflows = tree(base)
      data.fetch("workflows").each do |change|
        path, old, text = change.values_at("path", "old", "new")
        return 1 unless workflows[path] == old
        text.nil? ? workflows.delete(path) : workflows[path] = text
      end
      return errors(workflows, data.fetch("environments")).empty? ? 0 : 1
    end
    base, head, *trusted = args
    raise ArgumentError unless [base, head].all? { |sha| sha&.match?(/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/) }
    result = errors(tree(head), trusted)
    paths = git("diff", "--name-only", "--no-renames", "-z", base, head, "--").split("\0")
    control = paths.any? { |p| p.match?(%r{(?:\A(?:\.github/|scripts/|tests/|config/factory/|\.gitleaks|\.swiftlint|CODEOWNERS\z)|(?:\A|/)factory\.(?:json|ya?ml)\z)}i) }
    puts JSON.generate({ "control_plane" => control, "errors" => result })
    result.empty? ? 0 : 1
  rescue KeyError, ArgumentError, JSON::ParserError
    warn "Unable to evaluate workflow invariants; refusing the change."
    1
  end
end

exit FactoryWorkflowInvariants.main(ARGV) if $PROGRAM_NAME == __FILE__
