# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/factory/workflow-invariants"

class WorkflowInvariantsTest < Minitest::Test
  I = FactoryWorkflowInvariants
  SHA = "a" * 40
  VERIFIED = %w[factory factory-write factory-assign factory-checks].freeze
  CHECKS = ".github/workflows/factory-trusted-checks.yml"

  def workflow(job, id = "evaluate", event = "workflow_run")
    { "on" => { event => nil }, "permissions" => {}, "jobs" => { id => job } }
  end

  def policy(w, path = CHECKS, trusted = VERIFIED)
    I.validate(path, YAML.dump(w), trusted)
  end

  def reader
    {
      "runs-on" => "ubuntu-latest", "environment" => "factory", "steps" => [
        { "uses" => "actions/checkout@#{SHA}", "with" => { "ref" => "main", "persist-credentials" => false } },
        { "env" => { "FILTER" => "${{ secrets.FACTORY_PRIVACY_DENYLIST }}" }, "run" => "python3 guard.py" }
      ]
    }
  end

  def test_repository_workflows
    root = File.expand_path("..", __dir__)
    files = Dir.glob("#{root}/.github/workflows/*.{yml,yaml}").to_h { |p| [p.delete_prefix("#{root}/"), File.read(p)] }
    assert_empty I.errors(files, VERIFIED)
  end

  def test_secret_requires_exact_job_and_verified_environment
    assert_empty policy(workflow(reader))
    refute_empty policy(workflow(reader), CHECKS, ["factory-write"])
    refute_empty policy(workflow(reader), ".github/workflows/example.yml")
    refute_empty policy(workflow(reader, "unrelated"))
    refute_empty policy(workflow(reader.merge("environment" => "${{ inputs.environment }}")))
    refute_empty policy(workflow(reader.merge("secrets" => "inherit")))
    refute_empty policy(workflow(reader.merge("outputs" => { "leak" => "${{ secrets.FACTORY_PRIVACY_DENYLIST }}" })))
    %w[secrets.OTHER secrets[key] toJSON(secrets)].each do |expression|
      j = reader
      j["steps"].last["if"] = expression
      refute_empty policy(workflow(j))
    end
    refute_empty policy(workflow(reader).merge("env" => { "ALL" => "${{ toJSON(secrets) }}" }))
  end

  def test_rejects_ambiguous_documents_and_mutable_or_local_actions
    w = workflow(reader)
    text = YAML.dump(w)
    refute_empty I.validate(CHECKS, "#{text}\nPermissions: {}\n", VERIFIED)
    refute_empty I.validate(CHECKS, "#{text}\n---\n{}\n", VERIFIED)
    %W[actions/checkout@main ./local@#{SHA} docker://example@#{SHA} external/unchecked@#{SHA}].each do |uses|
      w["jobs"]["evaluate"]["steps"][0]["uses"] = uses
      refute_empty policy(w)
    end
    refute_empty policy(workflow(reader, "evaluate", "pull_request_target"))
  end

  def test_credentials_cannot_load_branch_code_artifacts_or_cache
    %w[main HEAD].zip([true, false]).each do |ref, persist|
      j = reader
      j["steps"][0]["with"] = { "ref" => ref, "persist-credentials" => persist }
      refute_empty policy(workflow(j))
    end
    [{ "repository" => "example/other" }, { "ref" => "${{ github.event.workflow_run.head_sha }}" }].each do |change|
      j = reader
      j["steps"][0]["with"].merge!(change)
      refute_empty policy(workflow(j))
    end
    [{ "uses" => "actions/download-artifact@#{SHA}" }, { "uses" => "actions/cache/restore@#{SHA}" },
     { "run" => "gh pr checkout 1" }, { "run" => "gh run download 1" }, { "run" => "git fetch origin topic" },
     { "run" => "bash ${{ needs.inspect.outputs.file }}" }].each do |step|
      j = reader
      j["steps"] << step
      refute_empty policy(workflow(j))
    end
    refute_empty policy(workflow(reader.merge("cache-mode" => "read")))
  end

  def test_generated_planner_can_only_receive_same_run_artifacts
    step = { "uses" => "actions/download-artifact@#{SHA}", "with" => { "name" => "activation" } }
    j = { "runs-on" => "ubuntu-latest", "environment" => "factory", "steps" => [step] }
    w = workflow(j, "agent", "issues")
    assert_empty policy(w, I::PLANNER)
    refute_empty policy(w.merge("on" => ["workflow_run"]), I::PLANNER)
    step["with"]["run-id"] = "${{ inputs.run_id }}"
    refute_empty policy(w, I::PLANNER)
  end

  def test_controller_privileges_require_main_conjunct_and_closed_pr_only
    j = { "runs-on" => "ubuntu-latest", "if" => "!cancelled() && #{I::MAIN} && (!inputs.dry_run || inputs.probe)",
          "permissions" => { "issues" => "write" }, "steps" => [{ "run" => "echo synthetic" }] }
    w = workflow(j, "report").merge("on" => { "pull_request" => { "types" => ["closed"] } })
    assert_empty policy(w, I::CONTROLLER)
    refute_empty policy(w.merge("on" => { "pull_request" => nil }), I::CONTROLLER)
    refute_empty policy(w, ".github/workflows/example.yml")
    dispatch = workflow(j, "report", "workflow_dispatch")
    assert_empty policy(dispatch, ".github/workflows/example.yml")
    ["true", "#{I::MAIN} || true", "false && (#{I::MAIN} || true)", "contains('synthetic', '#{I::MAIN}')"].each do |guard|
      j["if"] = guard
      refute_empty policy(w, I::CONTROLLER)
      refute_empty policy(dispatch, ".github/workflows/example.yml")
    end
  end

  def test_app_key_is_only_a_mint_input_and_cannot_grant_merge_authority_to_issuer
    key = "${{ secrets.FACTORY_CHECKS_APP_PRIVATE_KEY }}"
    options = { "private-key" => key, "client-id" => "${{ vars.FACTORY_CHECKS_APP_CLIENT_ID }}", "permission-checks" => "read" }
    step = { "uses" => "actions/create-github-app-token@#{SHA}", "with" => options }
    j = { "runs-on" => "ubuntu-latest", "environment" => "factory-checks", "steps" => [step] }
    assert_empty policy(workflow(j, "publish"))
    refute_empty policy(workflow(j, "evaluate"))
    options["permission-contents"] = "write"
    refute_empty policy(workflow(j, "publish"))
    options.delete("permission-contents")
    step["env"] = { "COPY" => key }
    refute_empty policy(workflow(j, "publish"))
  end

  def test_writer_app_issues_scope_only_for_controller_canary
    text = File.read(File.expand_path("../#{I::CONTROLLER}", __dir__))
    assert_empty I.validate(I::CONTROLLER, text, VERIFIED)
    widened = text.sub("permission-workflows: write\n", "permission-workflows: write\n          permission-issues: write\n")
    refute_equal text, widened
    refute_empty I.validate(I::CONTROLLER, widened, VERIFIED)
  end

  def test_controller_probe_ref_requires_main_and_a_boolean_dispatch
    ref = "${{ inputs.dry_run && github.workflow_sha || 'main' }}"
    job = { "if" => I::MAIN, "steps" => [{ "uses" => "actions/checkout@#{SHA}",
            "with" => { "ref" => ref, "persist-credentials" => false } }] }
    inputs = { "dry_run" => { "type" => "boolean" } }
    w = workflow(job, "probe", "workflow_dispatch")
    w["on"]["workflow_dispatch"] = { "inputs" => inputs }
    w["on"]["workflow_run"] = nil
    assert_empty policy(w, I::CONTROLLER)
    refute_empty policy(w, ".github/workflows/other.yml")
    job["if"] += " || true"
    refute_empty policy(w, I::CONTROLLER)
    job["if"] = I::MAIN
    inputs["dry_run"]["type"] = "string"
    refute_empty policy(w, I::CONTROLLER)
    inputs["dry_run"]["type"] = "boolean"
    job["steps"][0]["with"]["ref"] = "${{ inputs.dry_run && inputs.branch || 'main' }}"
    refute_empty policy(w, I::CONTROLLER)
  end

  def test_required_contexts_cannot_be_spoofed_skipped_or_given_write_access
    job = { "steps" => [{ "run" => "echo synthetic" }] }
    w = { "on" => { "pull_request" => nil, "merge_group" => { "types" => ["checks_requested"] }, "push" => { "branches" => ["main"] } },
          "permissions" => {}, "jobs" => { "ci-core" => job, "ci-ios" => { "steps" => [{ "run" => "echo ios" }] } } }
    assert_empty policy(w, I::CI)
    refute_empty policy(w.merge("on" => w["on"].merge("push" => nil)), I::CI)
    refute_empty policy(w, ".github/workflows/example.yml")
    refute_empty policy(workflow(job.merge("name" => "${{ inputs.context }}"), "other", "push"), ".github/workflows/example.yml")
    refute_empty policy(w.merge("jobs" => { "ci-core" => job }), I::CI)
    [{ "if" => "false" }, { "continue-on-error" => true }, { "permissions" => { "contents" => "write" } }].each do |change|
      refute_empty policy(w.merge("jobs" => w["jobs"].merge("ci-core" => job.merge(change))), I::CI)
    end
    j = reader
    j["steps"] << { "run" => "gh pr merge --admin 1" }
    refute_empty policy(workflow(j))
  end
end
