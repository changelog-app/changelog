# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/factory/workflow-invariants"
require_relative "../scripts/factory/models"

class WorkflowInvariantsTest < Minitest::Test
  SHA = "a" * 40
  REPOSITORIES = %w[kivarsha/changelog changelog-app/changelog].freeze
  BASE = <<~YAML
    name: CI
    on: [push]
    permissions: {}
    jobs:
      ci-core:
        runs-on: ubuntu-latest
        permissions:
          contents: read
        steps:
          - uses: actions/checkout@#{SHA}
      ci-ios:
        runs-on: macos-latest
        steps:
          - run: echo ok
  YAML
  CI_BASE = BASE.sub("on: [push]", <<~YAML.chomp)
    on: {push: null, pull_request: null, merge_group: {types: [checks_requested]}}
    concurrency: #{JSON.generate(FactoryWorkflowInvariants::CI_CONCURRENCY)}
  YAML

  def check(text, trusted = [])
    FactoryWorkflowInvariants.validate(".github/workflows/example.yml", text, nil, trusted)
  end

  def check_ci(text, path = ".github/workflows/ci.yml")
    FactoryWorkflowInvariants.validate(path, text, nil, [])
  end

  def test_accepts_existing_minimal_workflow
    assert_empty check_ci(CI_BASE)
  end

  def test_rejects_missing_required_job
    refute_empty check_ci(CI_BASE.sub("ci-core:", "other:"))
    ios = CI_BASE.sub("name: CI", "name: CI iOS").sub("ci-ios:", "other:")
    refute_empty check_ci(ios, ".github/workflows/ci-ios.yml")
  end

  def test_required_job_with_dependencies_must_run_after_failed_or_skipped_jobs
    with_needs = CI_BASE.sub("ci-core:", "ci-core:\n    needs: ci-ios")
    refute_empty check_ci(with_needs)
    assert_empty check_ci(with_needs.sub("needs: ci-ios", "needs: ci-ios\n    if: always()"))
    assert_empty check_ci(with_needs.sub("needs: ci-ios", "needs: ci-ios\n    if: ${{ !cancelled() }}"))
    refute_empty check_ci(with_needs.sub("needs: ci-ios", "needs: ci-ios\n    if: ${{ success() }}"))
  end

  def test_core_cannot_suppress_base_preflight_or_its_result
    path = ".github/workflows/ci.yml"
    base = File.read(File.join(__dir__, "..", path))
    [
      ["needs: ci-preflight", "needs: []"],
      ["if: ${{ !cancelled() }}", "if: 'false'"],
      ["name: Require preflight", "name: Require preflight\n        continue-on-error: true"],
      ['run: test "$PREFLIGHT_RESULT" = success', "run: echo ignored"],
      ["jobs:", "defaults:\n  run:\n    shell: 'true {0}'\njobs:"]
    ].each do |old, replacement|
      changed = base.sub(old, replacement)
      refute_equal base, changed
      refute_empty FactoryWorkflowInvariants.validate(path, changed, base, [])
    end
  end

  def test_ios_workflow_runs_on_pull_requests_and_main_pushes
    path = File.join(__dir__, "..", ".github", "workflows", "ci-ios.yml")
    workflow = FactoryWorkflowInvariants.parse(File.read(path))
    events = workflow.fetch("on", workflow[true])
    assert events.key?("pull_request")
    assert_equal ["main"], events.fetch("push").fetch("branches")
    assert_empty FactoryWorkflowInvariants.validate(".github/workflows/ci-ios.yml", File.read(path), nil, [])
    changed = File.read(path).sub("contents: read", "contents: write")
    refute_empty FactoryWorkflowInvariants.validate(".github/workflows/ci-ios.yml", changed, nil, [])
  end

  def test_rejects_write_escalation
    refute_empty check_ci(CI_BASE.sub("contents: read", "contents: write"))
  end

  def test_required_ci_cannot_skip_queue_checks_or_share_cancellation_group
    { "ci.yml" => "ci-core", "ci-ios.yml" => "ci-ios" }.each do |filename, job|
      path = ".github/workflows/#{filename}"
      original = File.read(File.join(__dir__, "..", path))
      assert_empty check_ci(original, path)
      changes = [
        ->(events, _, _) { events.delete("merge_group") },
        ->(events, _, _) { events["merge_group"]["types"] = ["other"] },
        ->(events, _, _) { events["merge_group"]["paths"] = ["App/**"] },
        ->(events, _, _) { events["merge_group"]["branches"] = ["main"] },
        ->(_, concurrency, _) { concurrency["group"] = "${{ github.workflow }}-${{ github.ref }}" },
        ->(_, concurrency, _) { concurrency["cancel-in-progress"] = true },
        ->(_, _, required) { required["if"] = "github.event_name != 'merge_group'" },
        ->(_, _, required) { required["concurrency"] = "shared" },
        ->(_, _, required) { required["strategy"] = { "matrix" => { "example" => ["a", "b"] } } }
      ]
      changes.each_with_index do |change, i|
        workflow = FactoryWorkflowInvariants.parse(original)
        change.call(workflow.fetch("on", workflow[true]), workflow.fetch("concurrency"), workflow["jobs"].fetch(job))
        refute_empty check_ci(YAML.dump(workflow), path), "#{filename} mutation #{i}"
      end
    end
  end

  def test_rejects_ambiguous_permissions_and_step_keys
    assert_raises(ArgumentError) { check(BASE.sub("permissions: {}", "permissions: write-all\npermissions: {}")) }
    assert_raises(ArgumentError) { check(BASE.sub("- uses:", "- UsEs:")) }
  end

  def test_rejects_unpinned_action
    refute_empty check(BASE.sub(SHA, "v4"))
  end

  def test_rejects_local_action_with_fake_sha
    refute_empty check(BASE.sub("actions/checkout@#{SHA}", "./.github/actions/check@#{SHA}"))
  end

  def test_allows_new_read_permission_without_guard_diffing
    changed = BASE.sub("contents: read", "contents: read\n      actions: read")
    assert_empty check(changed)
  end

  def test_rejects_checkout_for_pull_request_target
    refute_empty check(BASE.sub("[push]", "[pull_request_target]"))
  end

  def test_rejects_shell_fetch_for_pull_request_target
    changed = BASE.sub("[push]", "[pull_request_target]")
                  .sub("uses: actions/checkout@#{SHA}", "run: git fetch origin refs/pull/42/head")
    refute_empty check(changed)
  end

  def test_requires_verified_main_only_environment_for_secret
    changed = BASE.sub("[push]", "[schedule]").sub("runs-on: ubuntu-latest", "runs-on: ubuntu-latest\n    environment: factory\n    env:\n      TOKEN: ${{ secrets.TOKEN }}")
    refute_empty check(changed)
    assert_empty check(changed, ["factory"])
    refute_empty check(changed.sub("[schedule]", "[push]"), ["factory"])
    ["merge_group", "[merge_group]", "{merge_group: {types: [checks_requested]}}"].each do |event|
      refute_empty check(changed.sub("[schedule]", event), ["factory"])
    end
  end

  def test_requires_trusted_environment_on_pull_request_target
    changed = BASE.sub("[push]", "[pull_request_target]")
                  .sub("runs-on: ubuntu-latest", "runs-on: ubuntu-latest\n    environment: factory\n    env:\n      TOKEN: ${{ secrets.TOKEN }}")
    refute_empty check(changed)
  end

  def test_repository_workflows_do_not_use_pull_request_target
    workflows = Dir.glob(File.join(__dir__, "..", ".github", "workflows", "*.yml"))
    refute_empty workflows
    workflows.each do |path|
      refute_match(/^\s*pull_request_target:/, File.read(path), path)
    end
  end

  def test_rejects_untrusted_workflow_run_checkout
    changed = BASE.sub("[push]", "[workflow_run]")
    refute_empty check(changed)
    assert_empty check(changed.sub("uses: actions/checkout@#{SHA}", "uses: actions/checkout@#{SHA}\n        with:\n          ref: main"))
    refute_empty check(changed.sub("uses: actions/checkout@#{SHA}", "uses: Actions/Checkout@#{SHA}\n        with:\n          repository: example/other\n          ref: main"))
  end

  def test_event_sha_checkout_requires_exclusive_workflow_run_trigger
    change = BASE.sub("uses: actions/checkout@#{SHA}", "uses: actions/checkout@#{SHA}\n        with:\n          ref: ${{ github.sha }}")
    ["workflow_run", "[workflow_run]", "{workflow_run: {workflows: [CI]}}"].each do |events|
      assert_empty check(change.sub("[push]", events))
    end
    refute_empty check(change.sub("[push]", "[workflow_run, pull_request]"))
    refute_empty check(change.sub("[push]", "{workflow_run: {}, pull_request: {}}"))
  end

  def test_watchdog_preserves_main_only_execution_and_daily_maintenance
    path = ".github/workflows/factory-watchdog.yml"
    text = File.read(File.join(__dir__, "..", path))
    workflow = FactoryWorkflowInvariants.parse(text)
    events = workflow.fetch("on", workflow[true])
    refute events.key?("workflow_run")
    assert_equal ["17 4 * * *"], events.fetch("schedule").map { |schedule| schedule.fetch("cron") }
    assert_equal FactoryWorkflowInvariants::LANE, workflow.fetch("concurrency")
    job = workflow.fetch("jobs").fetch("watchdog")
    assert_equal "github.ref == 'refs/heads/main'", job.fetch("if")
    checkout = job.fetch("steps").find { |step| step["uses"].to_s.start_with?("actions/checkout@") }
    assert_equal false, checkout.fetch("with").fetch("persist-credentials")
    assert_empty write_check(text, "factory-watchdog")
    refute_empty write_check(text.sub("ref: main", "ref: ${{ github.event.workflow_run.head_sha }}"), "factory-watchdog")
    refute_empty write_check(text.sub("ref: main", "ref: main\n          repository: example/untrusted"), "factory-watchdog")
    refute_empty write_check(text.sub("  workflow_call:", "  workflow_run:\n  workflow_call:"), "factory-watchdog")
  end

  def test_pages_build_and_deploy_require_the_reviewed_workflow
    path = FactoryWorkflowInvariants::DASHBOARD
    text = File.read(File.join(__dir__, "..", path))
    validate = ->(candidate, environments = ["factory"]) { FactoryWorkflowInvariants.validate(path, candidate, text, environments) }
    assert_empty validate.call(text)
    refute_empty validate.call(text, [])
    {
      "ref: main" => "ref: ${{ github.event.workflow_run.head_sha }}",
      "permissions: {}" => "permissions: {}\ndefaults: {run: {shell: 'true {0}'}}",
      "name: Guard final snapshot" => "name: Guard final snapshot\n        continue-on-error: true",
      "< site/data.json" => "< clean.json",
      "path: site/" => "path: ./",
      "needs: build" => "needs: build\n    continue-on-error: true",
      "id: deployment" => "run: echo unreviewed\n      - id: deployment",
      "uses: actions/deploy-pages@" => "uses: other/deploy-pages@"
    }.each do |old, replacement|
      changed = text.sub(old) { replacement }
      refute_equal text, changed
      refute_empty validate.call(changed), old
    end
  end

  def test_only_dashboard_deploy_may_request_pages_permissions_or_environment
    path = ".github/workflows/other.yml"
    template = BASE.sub("[push]", "[schedule]")
    ["Pages: write", "contents: read\n    environment: GITHUB-PAGES"].each do |replacement|
      errors = FactoryWorkflowInvariants.validate(path, template.sub("contents: read", replacement), nil, [])
      assert_includes errors, "#{path}: Pages deployment is not allowlisted"
    end
  end

  def test_dashboard_privacy_gate_fails_closed_without_printing_input
    root = File.expand_path("..", __dir__)
    workflow = FactoryWorkflowInvariants.parse(File.read(File.join(root, FactoryWorkflowInvariants::DASHBOARD)))
    gate = workflow.fetch("jobs").fetch("build").fetch("steps").find { |step| step["name"] == "Guard final snapshot" }.fetch("run")
    command, redirect = gate.split(" < ", 2)
    assert_equal "site/data.json", redirect.strip
    [
      ['{"title":"Synthetic milestone"}', "synthetic-private", true],
      ['{"title":"Synthetic\\u0020private"}', "synthetic-private", false],
      ['{"title":"test\\u0040example.invalid"}', "synthetic-private", false],
      [JSON.generate("title" => "ghp_" + "x" * 36), "synthetic-private", false],
      ['{"title":"Synthetic milestone"}', "", false],
      ["invalid json", "synthetic-private", false]
    ].each do |data, denylist, allowed|
      out, err, status = Open3.capture3({ "FACTORY_PRIVACY_DENYLIST" => denylist }, "bash", "-ec", command,
        stdin_data: data, chdir: root)
      assert_empty out
      assert_equal allowed, status.success?
      assert_equal allowed ? "" : "privacy check failed\n", err
    end
  end

  def test_rejects_inherited_secrets
    refute_empty check(BASE.sub("ci-ios:\n", "ci-ios:\n    secrets: inherit\n"))
  end

  def test_watchdog_passes_only_the_environment_key_to_both_merge_phases
    directory = File.join(__dir__, "..", ".github", "workflows")
    watchdog = FactoryWorkflowInvariants.parse(File.read(File.join(directory, "factory-watchdog.yml")))
    key = "FACTORY_APP_PRIVATE_KEY"
    %w[prepare arm].each do |phase|
      call = watchdog.fetch("jobs").fetch(phase)
      assert_equal phase, call.dig("with", "phase")
      assert_equal({ key => "${{ secrets.#{key} }}" }, call["secrets"])
      assert_equal "./.github/workflows/factory-auto-merge.yml", call["uses"]
    end
    merger = FactoryWorkflowInvariants.parse(File.read(File.join(directory, "factory-auto-merge.yml")))
    events = merger.fetch("on", merger[true])
    assert_equal({ key => { "required" => true } }, events.dig("workflow_call", "secrets"))
    job = merger.fetch("jobs").fetch("enable")
    assert_equal "factory-write", job["environment"]
    mint = job.fetch("steps").find { |step| step["uses"] == FactoryWorkflowInvariants::TOKEN_ACTION }
    assert_equal "${{ secrets.#{key} }}", mint.dig("with", "private-key")
  end

  def test_only_watchdog_can_call_local_merge_phases_with_election_outputs
    text = File.read(File.join(__dir__, "..", ".github", "workflows", "factory-watchdog.yml"))
    {
      "FACTORY_APP_PRIVATE_KEY: ${{ secrets.FACTORY_APP_PRIVATE_KEY }}" => "FACTORY_APP_PRIVATE_KEY: ${{ secrets.OTHER }}",
      "    with:\n      phase: prepare" => "      OTHER: ${{ secrets.OTHER }}\n    with:\n      phase: prepare",
      "phase: prepare" => "phase: arm",
      "needs.watchdog.outputs.tick == 'true'" => "true",
      "head: ${{ needs.elect.outputs.head }}" => "head: ${{ inputs.head }}",
      "needs.elect.outputs.valid == 'true'" => "always()",
      "needs.elect.outputs.valid == 'true' && github.run_attempt == 1" => "needs.elect.outputs.valid == 'true'",
      "if: ${{ !inputs.dry_run && github.run_attempt == 1 }}" => "if: always()",
      "needs.elect.outputs.record != '' && github.run_attempt == 1" => "always()",
      "needs: [elect, arm]" => "needs: elect",
      "!cancelled() && github.run_attempt == 1 && needs.elect.outputs.update" => "!cancelled() && needs.elect.outputs.update",
      "needs.update_behind.outputs.unused == 'true'" => "needs.update_behind.result == 'failure'",
      "needs.record.result == 'success'" => "always()",
      "uses: ./.github/workflows/factory-auto-merge.yml" => "uses: ./.github/workflows/other.yml"
    }.each do |old, replacement|
      changed = text.sub(old) { replacement }
      refute_equal text, changed
      refute_empty write_check(changed, "factory-watchdog"), old
    end
  end

  def test_remote_worker_cannot_bypass_reviewed_local_edges
    REPOSITORIES.each do |repository|
      %w[watchdog auto-merge assign decisions dependabot retro].each do |worker|
        text = <<~YAML
          on: [workflow_dispatch]
          permissions: {}
          jobs:
            worker:
              uses: #{repository}/.github/workflows/factory-#{worker}.yml@#{SHA}
        YAML
        path = ".github/workflows/example.yml"
        assert_equal ["#{path}: sweep calls must use reviewed edges at the caller revision"],
          FactoryWorkflowInvariants.validate(path, text, nil, [])
      end
    end
  end

  def test_tick_requires_complete_independent_sweeps_and_bounded_restart
    path = FactoryWorkflowInvariants::TICK
    text = File.read(File.join(__dir__, "..", path))
    validate = ->(candidate, trusted = %w[factory-assign factory-write]) {
      FactoryWorkflowInvariants.validate(path, candidate, text, trusted)
    }
    assert_empty validate.call(text)
    refute_empty validate.call(text, %w[factory-write])
    refute_empty validate.call(text, %w[factory-assign])
    mutations = [
      ->(w) { w.fetch("on", w[true]).delete("schedule") },
      ->(w) { w.fetch("on", w[true])["issue_comment"]["types"].delete("deleted") },
      ->(w) { w.fetch("on", w[true])["pull_request"] = { "types" => ["opened"] } },
      ->(w) { w["concurrency"]["group"] = "factory-tick" },
      ->(w) { w["jobs"].delete("dependabot") },
      ->(w) { w["jobs"]["retro"]["needs"] = "assign" },
      ->(w) { w["jobs"]["watchdog"]["if"] = "github.event_name == 'pull_request'" },
      ->(w) { w["jobs"]["assign"]["with"]["tick"] = false },
      ->(w) { w["jobs"]["assign"]["with"]["dry_run"] = false },
      ->(w) { w["jobs"]["assign"]["secrets"] = "inherit" },
      ->(w) { w["jobs"]["watchdog"]["secrets"].delete("FACTORY_APP_PRIVATE_KEY") },
      ->(w) { w["jobs"]["assign"]["secrets"]["GH_AW_AGENT_TOKEN"] = "${{ secrets.OTHER }}" },
      ->(w) { w["jobs"]["decisions"]["secrets"] = { "OTHER" => "${{ secrets.OTHER }}" } },
      ->(w) { w["jobs"]["inventory"]["if"] = "success()" },
      ->(w) { w["jobs"]["inventory"]["needs"].delete("assign") },
      ->(w) { w["jobs"]["inventory"].delete("concurrency") },
      ->(w) { w["jobs"]["inventory"]["permissions"]["contents"] = "write" },
      ->(w) { w["jobs"]["restart"]["permissions"]["issues"] = "write" },
      ->(w) { w["jobs"]["restart"]["steps"][0]["run"] = "true" }
    ]
    mutations.each do |mutate|
      workflow = FactoryWorkflowInvariants.parse(text)
      mutate.call(workflow)
      refute_empty validate.call(YAML.dump(workflow)), "mutation at line #{mutate.source_location.last}"
    end
  end

  def test_worker_entry_cannot_disable_tick_or_gain_a_secret
    path = ".github/workflows/factory-retro.yml"
    text = File.read(File.join(__dir__, "..", path))
    {
      "type: boolean" => "type: string",
      "inputs.tick == true" => "false",
      "  workflow_call:" => "  workflow_call:\n    secrets:\n      GH_AW_AGENT_TOKEN:\n        required: true",
      "  metrics:" => "  other:"
    }.each do |old, replacement|
      changed = text.sub(old) { replacement }
      refute_equal text, changed
      refute_empty write_check(changed, "factory-retro"), old
    end
  end

  def test_pull_request_close_survives_as_a_protected_signal
    path = FactoryWorkflowInvariants::SLOT_SIGNAL
    text = File.read(File.join(__dir__, "..", path))
    assert_empty FactoryWorkflowInvariants.validate(path, text, nil, [])
    ["Factory slot signal", "[closed, labeled]"].each do |old|
      changed = text.sub(old, old == "Factory slot signal" ? "Other" : "[labeled]")
      refute_empty FactoryWorkflowInvariants.validate(path, changed, nil, [])
    end
  end

  def write_workflow(job)
    worker = job == "update_behind" ? "watchdog" : "auto-merge"
    header = File.read(File.join(__dir__, "..", ".github", "workflows", "factory-#{worker}.yml")).split(/^permissions: /, 2).first
    text = header + <<~YAML
      permissions: {}
      jobs:
        #{job}:
          if: github.ref == 'refs/heads/main'
          environment: factory-write
          runs-on: ubuntu-24.04
          steps:
            - uses: actions/create-github-app-token@f418cff399f7aef4c2f0ad47e25ca7a6abbdd6fc
              id: app-token
              continue-on-error: true
              with:
                client-id: ${{ vars.FACTORY_APP_CLIENT_ID }}
                private-key: ${{ secrets.FACTORY_APP_PRIVATE_KEY }}
                owner: ${{ github.repository_owner }}
                repositories: ${{ github.event.repository.name || '!' }}
                permission-contents: write
                permission-pull-requests: write
                permission-workflows: write
    YAML
    if job == "update_behind"
      text = text.sub("jobs:", "concurrency: #{JSON.generate(FactoryWorkflowInvariants::LANE)}\njobs:")
                 .sub("    if: github.ref == 'refs/heads/main'", <<~GUARD.lines.map { |line| "    #{line}" }.join.rstrip)
                   needs: [elect, record]
                   if: >-
                     github.ref == 'refs/heads/main' && (inputs.tick == true || (!inputs.probe_pr && github.event_name == 'workflow_dispatch')) &&
                     needs.elect.outputs.update == 'true' && github.run_attempt == 1 && needs.record.outputs.recorded == 'true'
                 GUARD
      action = text.lines.drop_while { |line| !line.include?("- uses:") }.join
      text += action.sub("id: app-token", "id: app-token-retry\n        if: steps.app-token.outputs.token == ''")
      worker_jobs = FactoryWorkflowInvariants.parse(File.read(File.join(__dir__, "..", ".github", "workflows", "factory-watchdog.yml"))).fetch("jobs")
      siblings = YAML.dump(worker_jobs.except(job)).delete_prefix("---\n").lines.map { |line| "  #{line}" }.join
      return text + "  # sibling jobs\n" + siblings
    end

    text.sub("        continue-on-error: true\n", "")
        .sub("if: github.ref == 'refs/heads/main'", "if: github.ref == 'refs/heads/main' && !inputs.dry_run && github.run_attempt == 1 && (inputs.phase == 'prepare' || inputs.phase == 'arm')") +
      "          permission-checks: read\n          permission-statuses: read\n"
  end

  def write_check(text, workflow = "factory-auto-merge", trusted = %w[factory factory-write factory-assign])
    FactoryWorkflowInvariants.validate(".github/workflows/#{workflow}.yml", text, nil, trusted)
  end

  def test_repository_workflow_invariants
    root = File.expand_path("..", __dir__)
    paths = Dir.glob(".github/workflows/*.{yml,yaml}", base: root)
    smoke = FactoryWorkflowInvariants::SMOKE
    assert_empty FactoryWorkflowInvariants.smoke_inventory_errors(paths, File.read(File.join(root, smoke)))
    paths.each do |path|
      errors = FactoryWorkflowInvariants.validate(path, File.read(File.join(root, path)), nil, %w[factory factory-assign factory-write factory-checks])
      assert_empty errors, path
    end
  end

  def test_smoke_inventory_matches_runnable_filenames_including_self
    paths = %w[.github/workflows/factory-smoke.yml .github/workflows/factory-example.yaml .github/workflows/ci.yml
               .github/workflows/factory-example.md .github/workflows/nested/factory-example.yml]
    inventory = { "env" => { "SMOKE_WORKFLOWS" => "factory-smoke.yml\nfactory-example.yaml\n" } }
    validate = ->(files, workflow) { FactoryWorkflowInvariants.smoke_inventory_errors(files, workflow) }
    assert_empty validate.call(paths, YAML.dump(inventory))
    refute_empty validate.call(paths, nil)
    refute_empty validate.call(paths + [".github/workflows/factory-new.yml"], YAML.dump(inventory))
    refute_empty validate.call(paths - [".github/workflows/factory-example.yaml"], YAML.dump(inventory))
    %W[factory-smoke.yml\n factory-example.yaml\n factory-example.yaml\nfactory-example.yaml\n].each do |list|
      inventory["env"]["SMOKE_WORKFLOWS"] = list
      refute_empty validate.call(paths, YAML.dump(inventory))
    end
  end

  def test_factory_dispatch_requires_boolean_dry_run
    path = ".github/workflows/factory-example.yaml"
    workflow = FactoryWorkflowInvariants.parse(BASE)
    events = { "workflow_dispatch" => { "inputs" => { "dry_run" => { "type" => "boolean", "default" => false } } } }
    workflow[true] = events
    validate = -> { FactoryWorkflowInvariants.validate(path, YAML.dump(workflow), nil, []) }
    assert_empty validate.call
    events["workflow_dispatch"]["inputs"]["dry_run"]["type"] = "string"
    refute_empty validate.call
    events["workflow_dispatch"]["inputs"].delete("dry_run")
    refute_empty validate.call
    events.delete("workflow_dispatch")
    refute_empty validate.call
  end

  def test_smoke_recovery_requires_exact_main_workflow_and_verified_environment
    path = FactoryWorkflowInvariants::SMOKE
    text = File.read(File.join(__dir__, "..", path))
    validate = ->(candidate, environments = %w[factory-write], target = path) {
      FactoryWorkflowInvariants.validate(target, candidate, nil, environments)
    }
    assert_empty validate.call(text)
    refute_empty validate.call(text, [])
    refute_empty validate.call(text, %w[factory-write], ".github/workflows/other.yml")
    {
      "branches: [main]" => "branches: ['**']",
      "if: github.event_name == 'push'" => "if: always()",
      "failure() &&" => "always() &&",
      "ref: main" => "ref: ${{ github.head_ref }}",
      "environment: factory-write" => "environment: factory",
      "verified_failure: ${{ steps.probes.outputs.verified_failure }}" => "verified_failure: 'true'",
      "        if: needs.probe.outputs.verified_failure == 'true'\n        id: app-token" => "        id: app-token",
      "- name: Propose checked revert\n        if: needs.probe.outputs.verified_failure == 'true'" => "- name: Propose checked revert",
      "issues: write\n      pull-requests: read" => "issues: write\n      pull-requests: write",
      "failed_workflow: ${{ steps.probes.outputs.failed_workflow }}" => "failed_workflow: other"
    }.each do |old, replacement|
      changed = text.sub(old) { replacement }
      refute_equal text, changed
      refute_empty validate.call(changed), old
    end
  end

  def test_write_jobs_require_exact_identity_verified_environment_and_main_guard
    text = write_workflow("enable")
    assert_empty write_check(text)
    refute_empty write_check(text, "other")
    refute_empty write_check(text.sub("enable:", "other:"))
    refute_empty write_check(text.sub("environment: factory-write", "environment: factory"))
    refute_empty write_check(text, "factory-auto-merge", ["factory"])
    refute_empty write_check(text.sub("==", "!="))
    refute_empty write_check(text.sub("workflow_dispatch:", "pull_request:"))
    run = text.sub("workflow_dispatch:", "workflow_run:\n    workflows: [CI, CI iOS]\n    types: [completed]")
    refute_empty write_check(run)
    refute_empty write_check(text.sub("workflow_dispatch:\n    inputs:", "workflow_dispatch:\n    inputs:\n      phase: {type: string}"))
    refute_empty write_check(text.sub(" && (inputs.phase == 'prepare' || inputs.phase == 'arm')", ""))
    refute_empty write_check(text.sub(" && github.run_attempt == 1", ""))
    refute_empty write_check(text.sub("environment: factory-write", "environment: factory-write\n    permissions: {pull-requests: write}"))
  end

  def test_key_only_allowed_as_vetted_action_input
    text = write_workflow("enable")
    {
      "f418cff399f7aef4c2f0ad47e25ca7a6abbdd6fc" => SHA,
      "id: app-token" => "id: other",
      "with:" => "continue-on-error: true\n        with:",
      "private-key:" => "other-key:",
      "secrets.FACTORY_APP_PRIVATE_KEY" => "secrets['FACTORY_APP_PRIVATE_KEY']",
      "repositories: ${{ github.event.repository.name || '!' }}" => "repositories: ${{ github.event.repository.name }}",
      "permission-workflows: write" => "permission-workflows: read",
      "permission-contents: write" => "permission-contents: write\n          permission-issues: write",
      "steps:" => "env:\n      OTHER: ${{ secrets.OTHER }}\n    steps:",
      "- uses:" => "- name: ${{ toJSON(secrets) }}\n        uses:"
    }.each { |from, to| refute_empty write_check(text.sub(from, to)), from }
  end

  def test_other_verified_jobs_cannot_select_key_or_whole_secrets_context
    job = BASE.sub("[push]", "[schedule]").sub("runs-on: ubuntu-latest", "environment: factory\n    runs-on: ubuntu-latest")
    %w[secrets.FACTORY_APP_PRIVATE_KEY secrets.factory_app_private_key
       secrets['FACTORY_APP_PRIVATE_KEY'] secrets[vars.name] toJSON(secrets) secrets.*].each do |expression|
      refute_empty check(job.sub("steps:", "env:\n      KEY: ${{ #{expression} }}\n    steps:"), ["factory"]), expression
    end
    refute_empty check(job.sub("steps:", "if: secrets[vars.name]\n    steps:"), ["factory"])
    refute_empty check(job.sub("steps:", "env:\n      KEY: ${{ format('a}}b', secrets[vars.name]) }}\n    steps:"), ["factory"])
    refute_empty check(job.sub("environment: factory", "environment: ${{ vars.environment }}"))
    refute_empty check(job.sub("environment: factory", "environment: FACTORY-WRITE"))
    refute_empty check(job.sub("environment: factory", "environment: FACTORY-CHECKS"), ["FACTORY-CHECKS"])
  end

  def test_assignment_token_cannot_move_to_other_verified_jobs_or_environments
    job = BASE.sub("runs-on: ubuntu-latest", "environment: factory\n    runs-on: ubuntu-latest")
    %w[secrets.gh_aw_agent_token secrets['GH_AW_AGENT_TOKEN']].each do |expression|
      refute_empty check(job.sub("steps:", "env:\n      TOKEN: ${{ #{expression} }}\n    steps:"), ["factory"])
    end
    refute_empty check(job.sub("environment: factory", "environment: FACTORY-ASSIGN"), ["FACTORY-ASSIGN"])
  end

  def test_assignment_job_requires_reviewed_inline_body_and_environment
    path = ".github/workflows/factory-assign.yml"
    text = File.read(File.join(__dir__, "..", path))
    assert_empty write_check(text, "factory-assign")
    refute_empty write_check(text, "factory-assign", ["factory"])
    refute_empty write_check(text, "other")
    refute_empty write_check(text.sub("environment: factory-assign", "environment: factory"), "factory-assign")
    refute_empty write_check(text.sub("GH_TOKEN: ${{ secrets.GH_AW_AGENT_TOKEN }}", "EXTRA: ${{ secrets.GH_AW_AGENT_TOKEN }}"), "factory-assign")
    refute_empty write_check("defaults:\n  run:\n    shell: sh\n" + text, "factory-assign")
  end

  def test_update_job_allows_only_one_conditional_retry_and_read_only_workflow_token
    text = write_workflow("update_behind")
    assert_empty write_check(text, "factory-watchdog")
    refute_empty write_check(text.sub("id: app-token-retry", "id: app-token"), "factory-watchdog")
    refute_empty write_check(text.sub("if: steps.app-token.outputs.token == ''", "if: always()"), "factory-watchdog")
    refute_empty write_check(text.sub("environment: factory-write", "environment: factory-write\n    permissions: {contents: write}"), "factory-watchdog")
  end

  def test_branch_update_requires_trusted_tick_and_reserved_candidate
    text = write_workflow("update_behind")
    {
      "  workflow_call:" => "  workflow_run:\n  workflow_call:",
      "!inputs.probe_pr && " => "",
      "inputs.tick == true" => "true",
      "github.event_name == 'workflow_dispatch'" => "true",
      "needs.elect.outputs.update == 'true'" => "always()",
      " && needs.record.outputs.recorded == 'true'" => "",
      " && github.run_attempt == 1" => "",
      "needs: [elect, record]" => "needs: [elect, arm]",
      "|| 'factory-watchdog'" => "|| github.run_id"
    }.each do |old, replacement|
      changed = text.sub(old) { replacement }
      refute_equal text, changed
      refute_empty write_check(changed, "factory-watchdog"), old
    end
  end

  def test_branch_update_never_falls_back_to_workflow_token
    path = File.join(__dir__, "..", ".github", "workflows", "factory-watchdog.yml")
    job = FactoryWorkflowInvariants.parse(File.read(path)).fetch("jobs").fetch("update_behind")
    update = job.fetch("steps").select { |step| step.fetch("run", "").include?("--update-behind") }
    assert_equal 1, update.size
    assert_equal "steps.app-token.outputs.token != '' || steps.app-token-retry.outputs.token != ''", update.first.fetch("if")
    assert_equal "${{ steps.app-token.outputs.token || steps.app-token-retry.outputs.token }}", update.first.fetch("env").fetch("GH_TOKEN")
  end

  def test_check_key_is_limited_to_the_protected_publisher_token_step
    path = ".github/workflows/factory-trusted-checks.yml"
    text = File.read(File.join(__dir__, "..", path))
    validate = ->(workflow) { FactoryWorkflowInvariants.validate(path, workflow, nil, %w[factory factory-write factory-checks]) }
    assert_empty validate.call(text)
    refute_empty FactoryWorkflowInvariants.validate(path, text, nil, %w[factory factory-write])
    assert_equal "factory", FactoryWorkflowInvariants.parse(text).dig("jobs", "evaluate", "environment")
    {
      "publish:" => "other:",
      "environment: factory-checks" => "environment: factory-write",
      "vars.FACTORY_CHECKS_APP_CLIENT_ID" => "vars.FACTORY_APP_CLIENT_ID",
      "secrets.FACTORY_CHECKS_APP_PRIVATE_KEY" => "secrets.FACTORY_APP_PRIVATE_KEY",
      "permission-checks: ${{ inputs.dry_run && 'read' || 'write' }}" => "permission-checks: write",
      "secrets.COPILOT_GITHUB_TOKEN" => "secrets.FACTORY_CHECKS_APP_PRIVATE_KEY",
      "secrets.FACTORY_PRIVACY_DENYLIST" => "secrets['factory_checks_app_private_key']",
      "needs.evaluate.outputs.report != ''" => "true"
    }.each do |from, to|
      changed = text.sub(from, to)
      refute_equal text, changed
      refute_empty validate.call(changed), from
    end
  end

  def test_update_job_only_checks_out_main_without_credentials
    text = write_workflow("update_behind")
    checkout = <<~YAML.lines.map { |line| "      #{line}" }.join
      - uses: actions/checkout@#{SHA}
        with:
          ref: main
          persist-credentials: false
    YAML
    checked = text.sub("  # sibling jobs\n") { checkout + "  # sibling jobs\n" }
    assert_empty write_check(checked, "factory-watchdog")
    refute_empty write_check(checked.sub("ref: main", "ref: ${{ github.head_ref }}"), "factory-watchdog")
    refute_empty write_check(checked.sub("persist-credentials: false", "persist-credentials: true"), "factory-watchdog")
    refute_empty write_check(checked.sub("ref: ", "repository: other/repo\n          ref: "), "factory-watchdog")
    refute_empty write_check(write_workflow("enable") + checkout)
    ["gh pr checkout 42", "git fetch origin refs/pull/42/head", "echo ${{ inputs.probe_pr }}"].each do |command|
      refute_empty write_check(text.sub("  # sibling jobs\n") { "      - run: #{command}\n  # sibling jobs\n" }, "factory-watchdog")
    end
  end

  def test_flags_control_plane_paths
    assert FactoryWorkflowInvariants.control_plane?(["scripts/repo-settings/apply.sh"])
    assert FactoryWorkflowInvariants.control_plane?(["scripts/nested/example.py"])
    assert FactoryWorkflowInvariants.control_plane?(["scripts/factory/workflow-invariants.rb"])
    assert FactoryWorkflowInvariants.control_plane?([".github/workflows/ci.yml"])
    assert FactoryWorkflowInvariants.control_plane?([".github/rulesets/main.json"])
    assert FactoryWorkflowInvariants.control_plane?(["config/factory/settings.yml"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/workflow_invariants_test.rb"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/factory_fixtures.py"])
    assert FactoryWorkflowInvariants.control_plane?([".gitleaks.toml"])
    assert FactoryWorkflowInvariants.control_plane?(["scripts/install-ci-tools.sh"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_ci_concurrency.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_assignment_isolation.py"])
    refute FactoryWorkflowInvariants.control_plane?(["Packages/Core/Sources/Core/CareEvent.swift"])
    refute FactoryWorkflowInvariants.control_plane?(["App/FactoryView.swift"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_command_acks.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_watchdog.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_tick.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_sweep_transport.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_tick_workflow.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_smoke_recovery.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_merge_candidate.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_decision_reactions.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_watchdog_nudge.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_runner_recovery.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_session_recovery.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_major_session.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_metrics.py"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_retro.py"])
    assert FactoryWorkflowInvariants.control_plane?(["scripts/check.sh"])
    assert FactoryWorkflowInvariants.control_plane?(["tests/test_agent_checks.py"])
  end

  def test_repository_model_policy
    root = File.expand_path("..", __dir__)
    config = FactoryModels.load(File.join(root, ".github/factory/models.yml"))
    workflows = Dir.glob(File.join(root, ".github/workflows/*.md"))
    refute_empty workflows
    workflows.each do |path|
      FactoryModels.validate_workflow(config, File.basename(path), File.read(path))
    end
    Dir.glob(File.join(root, ".github/agents/*.agent.md")).each do |path|
      FactoryModels.validate_agent(config, File.read(path))
    end
  end

  def test_rejects_unpinned_or_unapproved_model_knobs
    root = File.expand_path("..", __dir__)
    config = FactoryModels.load(File.join(root, ".github/factory/models.yml"))
    workflow = File.read(File.join(root, ".github/workflows/factory-planner.md"))
    assert_raises(ArgumentError) do
      FactoryModels.validate_workflow(config, "factory-planner.md", workflow.sub("model: gpt-6.2-astra", "model: auto"))
    end
    assert_raises(ArgumentError) do
      FactoryModels.validate_workflow(config, "factory-planner.md", workflow.sub("    model: gpt-6.2-astra\n", ""))
    end
    assert_raises(ArgumentError) { FactoryModels.validate_agent(config, "---\nname: test\n---\n") }
    assert_raises(ArgumentError) { FactoryModels.validate_agent(config, "---\nmodel: claude-haiku-5.5\n---\n") }
  end

  def test_compiled_planner_and_detector_use_policy_without_fallback
    root = File.expand_path("..", __dir__)
    config = FactoryModels.load(File.join(root, ".github/factory/models.yml"))
    lock = YAML.safe_load_file(File.join(root, ".github/workflows/factory-planner.lock.yml"))
    { "agent" => "planner", "detection" => "threat_detection" }.each do |job, role|
      environments = lock.fetch("jobs").fetch(job).fetch("steps").filter_map { |step| step["env"] }
      model_envs = environments.select { |env| env.key?("COPILOT_MODEL") }
      assert_equal 1, model_envs.length
      assert_equal FactoryModels.for_role(config, role, "gh_aw"), model_envs.first.fetch("COPILOT_MODEL")
      refute model_envs.first.key?("GH_AW_MODEL_FALLBACK")
    end
  end
end
