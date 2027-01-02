# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require_relative "../scripts/factory/workflow-invariants"
require_relative "../scripts/factory/models"
require_relative "../scripts/supabase-deploy-proof"

class WorkflowInvariantsTest < Minitest::Test
  I = FactoryWorkflowInvariants
  SHA = "a" * 40
  VERIFIED = %w[factory factory-write factory-assign testflight supabase].freeze
  EVENTS = { "pull_request" => { "types" => ["closed"] }, "push" => { "branches" => ["main"] } }.freeze

  def workflow(job, id = "privacy", event = nil)
    { "on" => event ? { event => nil } : EVENTS, "permissions" => {}, "jobs" => { id => job } }
  end

  def policy(w, path = I::CONTROLLER, trusted = VERIFIED)
    I.validate(path, YAML.dump(w), trusted)
  end

  def reader
    {
      "runs-on" => "ubuntu-latest", "environment" => "factory", "if" => I::MAIN, "steps" => [
        { "uses" => "actions/checkout@#{SHA}", "with" => { "ref" => "main", "persist-credentials" => false } },
        { "env" => { "FILTER" => "${{ secrets.FACTORY_PRIVACY_DENYLIST }}" }, "run" => "python3 guard.py" }
      ]
    }
  end

  def test_model_policy_pins_every_role_in_its_workflow
    root = File.expand_path("..", __dir__)
    roles = FactoryModels.load(File.join(root, ".github/factory/models.yml"))
    assert_empty FactoryModels.check(roles, root)
    %w[planner plan_critic build_critic final_critic threat_detection].each do |role|
      refute_empty FactoryModels.check(roles.merge(role => "gpt-0-unused"), root), role
    end
  end

  def test_repository_workflows
    root = File.expand_path("..", __dir__)
    files = Dir.glob("#{root}/.github/workflows/*.{yml,yaml}").to_h { |p| [p.delete_prefix("#{root}/"), File.read(p)] }
    assert_empty I.errors(files, VERIFIED)
  end

  def test_secret_requires_exact_job_and_verified_environment
    assert_empty policy(workflow(reader))
    refute_empty policy(workflow(reader), I::CONTROLLER, ["factory-write"])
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

  def test_supabase_check_prints_only_redacted_counts_to_the_summary
    path = File.expand_path("../#{I::SUPABASE_CHECK}", __dir__)
    text = File.read(path)
    workflow = I.parse(text).transform_keys { |key| key == true ? "on" : key }
    job = workflow["jobs"].fetch("check")
    check = ->(change) { policy(workflow.merge(change), I::SUPABASE_CHECK) }
    assert_empty check.call({})
    refute_empty policy(workflow, I::SUPABASE_CHECK, VERIFIED - ["supabase"])
    count = job["steps"].last
    raw = 'cat "$RUNNER_TEMP/rows.json" >> "$GITHUB_STEP_SUMMARY"'
    [count["run"].sub(" | python3 -I scripts/supabase_redact.py", ""), count["run"].sub("set -o pipefail\n", ""),
     "#{count['run']}#{raw}\n", count["run"].sub("supabase_sync_check.py", "supabase_sync_check.py --raw")].each do |run|
      refute_empty check.call("jobs" => { "check" => job.merge("steps" => [job["steps"].first, count.merge("run" => run)]) })
    end
    refute_empty check.call("jobs" => { "check" => job.merge("steps" => [*job["steps"], { "run" => raw }]) })
    refute_empty check.call("jobs" => { "check" => job.merge(
      "steps" => [job["steps"].first, count.merge("env" => count["env"].merge("DEBUG" => "1"))]) })
    refute_empty check.call("jobs" => { "check" => job.merge(
      "steps" => [job["steps"].first, count.merge("env" => count["env"].merge("P" => "${{ secrets.SUPABASE_DB_PASSWORD }}"))]) })
    [job.except("if"), job.merge("environment" => "factory"), job.merge("permissions" => { "contents" => "write" })].each do |bad|
      refute_empty check.call("jobs" => { "check" => bad })
    end
    refute_empty check.call("on" => { "workflow_dispatch" => workflow["on"]["workflow_dispatch"], "push" => nil })
    refute_empty check.call("jobs" => { "check" => job, "extra" => { "steps" => [{ "run" => "true" }] } })
  end

  def test_supabase_deploy_is_one_main_only_train
    deploy = I.parse(File.read(File.expand_path("../#{I::SUPABASE}", __dir__)))
      .transform_keys { |key| key == true ? "on" : key }
    job = deploy["jobs"].fetch("deploy")
    check = ->(change) { policy(deploy.merge(change), I::SUPABASE) }
    assert_empty check.call({})
    refute_empty policy(deploy, I::SUPABASE, VERIFIED - ["supabase"])
    %w[pull_request workflow_run schedule].each do |trigger|
      refute_empty check.call("on" => deploy["on"].merge(trigger => nil))
    end
    # Dispatch re-runs the self-test on current main only: no inputs, job pinned to main.
    assert_empty check.call("on" => deploy["on"].merge("workflow_dispatch" => {}))
    refute_empty check.call("on" => deploy["on"].merge("workflow_dispatch" => { "inputs" => { "ref" => { "type" => "string" } } }))
    refute_empty check.call("jobs" => { "deploy" => job.except("if") })
    refute_empty check.call("jobs" => { "deploy" => job.merge("if" => "always()") })
    [{ "branches" => ["main"] }, { "paths" => ["supabase/**"] },
     { "branches" => ["main"], "paths" => ["**"] }].each do |push|
      refute_empty check.call("on" => { "push" => push, "workflow_dispatch" => nil })
    end
    refute_empty check.call("concurrency" => { "group" => "supabase-deploy", "cancel-in-progress" => true })
    [{ "permissions" => { "issues" => "write", "contents" => "read" } }, { "environment" => "factory" },
     { "runs-on" => "self-hosted" },
     { "steps" => job["steps"] + [{ "run" => "true", "env" => { "T" => "${{ secrets.OTHER }}" } }] }].each do |change|
      refute_empty check.call("jobs" => { "deploy" => job.merge(change) })
    end
    refute_empty check.call("jobs" => { "deploy" => job, "extra" => { "steps" => [{ "run" => "true" }] } })
  end

  def test_deploy_proof_requires_every_named_check_and_never_echoes_arbitrary_bodies
    body = <<~RESULT
      device-background 400 BadDeviceToken 3
      device-widgets 400 BadDeviceToken 5
      device-liveactivity 400 BadDeviceToken 4
      channel-create 201 - 20
      channel-broadcast 200 - 7
      channel-delete 204 - 8
      siwa-client-secret 400 invalid_grant 6
    RESULT
    output, = capture_io { assert SupabaseDeployProof.report("200", body) }
    assert_equal body.lines(chomp: true).map { |line| "#{line} PASS" }, output.lines(chomp: true)
    [body.lines[0...-1].join, body + body.lines.first, body.sub("200 -", "400 -"),
     body.sub("channel-delete", "channel-create"), body.sub("invalid_grant", "untrusted-value")].each do |invalid|
      output, = capture_io { refute SupabaseDeployProof.report("200", invalid) }
      refute_includes output, "untrusted-value"
    end
    capture_io { refute SupabaseDeployProof.report("502", body) }
    failed = body.sub("400 invalid_grant", "0 SIWA_PRIVATE_KEY")
    output, = capture_io { refute SupabaseDeployProof.report("502", failed) }
    assert_includes output, "siwa-client-secret 0 SIWA_PRIVATE_KEY 6 FAIL"
  end

  def test_deploy_masks_project_key_before_first_use_and_keeps_access_token_at_management_host
    ref = "a" * 20
    project_key = "sb_secret_synthetic"
    access = "synthetic-access"
    vars = { "SUPABASE_PROJECT_ID" => ref, "SUPABASE_ACCESS_TOKEN" => access }
    keys = [{ "type" => "secret", "api_key" => project_key }]
    response = Struct.new(:code, :body)
    calls = []
    request = lambda do |host, message|
      calls << host
      if calls.size == 1
        assert_equal "api.supabase.com", host
        assert_equal "/v1/projects/#{ref}/api-keys?reveal=true", message.path
        assert_equal ["Bearer", access].join(" "), message["Authorization"]
        response.new("200", keys.to_json)
      else
        assert_equal "::add-mask::#{project_key}\n", $stdout.string
        assert_equal "#{ref}.supabase.co", host
        assert_equal "POST", message.method
        assert_equal "/functions/v1/apns-selftest", message.path
        assert_equal project_key, message["apikey"]
        assert_nil message["Authorization"]
        response.new("401", "untrusted upstream response")
      end
    end
    output, = capture_io do
      ENV.stub(:fetch, ->(name) { vars.fetch(name) }) do
        SupabaseDeployProof.stub(:request, request) { refute SupabaseDeployProof.run }
      end
    end
    assert_equal 2, calls.length
    refute_includes output, access
    refute_includes output, "untrusted upstream response"
    assert_equal 1, output.scan(project_key).size
  end

  def test_rejects_ambiguous_documents_and_mutable_or_local_actions
    w = workflow(reader)
    text = YAML.dump(w)
    refute_empty I.validate(I::CONTROLLER, "#{text}\nPermissions: {}\n", VERIFIED)
    refute_empty I.validate(I::CONTROLLER, "#{text}\n---\n{}\n", VERIFIED)
    %W[actions/checkout@main ./local@#{SHA} docker://example@#{SHA} external/unchecked@#{SHA}].each do |uses|
      w["jobs"]["privacy"]["steps"][0]["uses"] = uses
      refute_empty policy(w)
    end
    refute_empty policy(workflow(reader, "privacy", "pull_request_target"))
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

  def test_testflight_secrets_only_in_the_main_push_release_job
    ci = YAML.safe_load(File.read(File.expand_path("../.github/workflows/ci.yml", __dir__)), aliases: false)
      .transform_keys { |key| key == true ? "on" : key }
    release = ci["jobs"]["testflight"]
    check = ->(job, id = "testflight") { policy(ci.merge("jobs" => ci["jobs"].merge(id => job)), I::CI) }
    assert_empty check.call(release)
    refute_empty check.call(release.merge("if" => "needs.ci-ios.result == 'success'"))
    refute_empty check.call(release.merge("if" => release["if"].sub("github.event_name == 'push'", "true")))
    refute_empty check.call(release.merge("if" => release["if"].sub("github.event_name == 'push'", "(github.event_name == 'push' || true)")))
    refute_empty check.call(release.merge("runs-on" => "self-hosted"))
    refute_empty check.call(release.merge("runs-on" => "macos-latest"))
    assert_equal "xcode-27", release["runs-on"]
    refute_empty check.call(release.merge("container" => "example/image"))
    refute_empty check.call(release.merge("permissions" => { "contents" => "write" }))
    refute_empty check.call(release, "ci-ios")
  end

  def test_every_macos_job_pins_its_xcode_and_fails_red_without_it
    # Owner decision 2026-12-17: iOS 27 SDK only; CodeQL build alone stays on macos-26 + Xcode 26.6.
    ci = I.parse(File.read(File.expand_path("../#{I::CI}", __dir__))).transform_keys { |key| key == true ? "on" : key }
    check = ->(id, job) { policy(ci.merge("jobs" => ci["jobs"].merge(id => job)), I::CI) }
    %w[ci-ios-test ci-ios-screens qa-tour-shipped qa-tour-light qa-tour-ax5 testflight build].each do |id|
      job = ci["jobs"][id]
      assert_empty check.call(id, job)
      refute_empty check.call(id, job.merge("env" => {}))
      refute_empty check.call(id, job.merge("env" => { "DEVELOPER_DIR" => "/Applications/Xcode.app/Contents/Developer" }))
      refute_empty check.call(id, job.merge("steps" => job["steps"].reject { |s| s["run"].to_s.start_with?("bash scripts/require-xcode.sh") }))
      refute_empty check.call(id, job.merge("runs-on" => "macos-latest"))
    end
    timer = I.parse(File.read(File.expand_path("../#{I::TIMER}", __dir__)))
    job = timer["jobs"]["ci-ios-timer"]
    refute_empty policy(timer.merge("jobs" => { "ci-ios-timer" => job.merge("env" => {}) }), I::TIMER)
    test = ci["jobs"]["ci-ios-test"]
    old = test.merge("runs-on" => "macos-26", "env" => { "DEVELOPER_DIR" => "/Applications/Xcode_26.6.app/Contents/Developer" },
                     "steps" => test["steps"].map { |s| s["run"] == "bash scripts/require-xcode.sh 27.2" ? s.merge("run" => "bash scripts/require-xcode.sh 26.6") : s })
    refute_empty check.call("ci-ios-test", old)  # Only `build` may use the iOS 26 SDK.
    refute_empty check.call("ci-ios-test", test.merge("runs-on" => "${{ vars.IOS_RUNNER || 'xcode-27' }}"))
    # Linux has the Swift of that Xcode (`xcrun swift --version`): 6.2.3 refused code the Macs had compiled (#892).
    xcode = I::XCODE["xcode-27"]
    swift = { "27.2" => "6.4.2" }.fetch(xcode) { flunk "Name the Swift of Xcode #{xcode} here and set it in the three places below" }
    setup = I.parse(File.read(File.expand_path("../.github/workflows/copilot-setup-steps.yml", __dir__)))
    pins = [ci["jobs"]["ci-core"], setup["jobs"]["copilot-setup-steps"]].map do |linux|
      linux["steps"].find { |s| s["uses"].to_s.start_with?("swift-actions/setup-swift@") }.dig("with", "swift-version")
    end
    assert_equal [swift] * 3, [File.read(File.expand_path("../.swift-version", __dir__)).strip, *pins]
  end

  def test_codeql_cache_keeps_every_repo_target_under_the_tracer
    ci = I.parse(File.read(File.expand_path("../#{I::CI}", __dir__))).transform_keys { |key| key == true ? "on" : key }
    build = ci["jobs"]["build"]
    check = ->(job, id = "build") { policy(ci.merge("jobs" => ci["jobs"].merge(id => job)), I::CI) }
    purge = build["steps"].find { |s| s["name"] == "Drop repo targets' simulator outputs" }
    traced = build["steps"].find { |s| s["name"] == "Build unsigned simulator app" }
    assert_empty check.call(build)
    refute_empty check.call(build.merge("steps" => build["steps"] - [purge]))
    late = build["steps"] - [purge]
    refute_empty check.call(build.merge("steps" => late.insert(late.index(traced), purge)))
    refute_empty check.call(build.merge("steps" => build["steps"].map do |s|
      s.equal?(traced) ? s.merge("run" => s["run"].sub(/# Tripwire.*\z/m, "")) : s
    end))
    test = ci["jobs"]["ci-ios-test"]
    cache = build["steps"].find { |s| s["uses"].to_s.start_with?("actions/cache/restore") }
    refute_empty check.call(test.merge("steps" => [cache, *test["steps"]]), "ci-ios-test")
  end

  def test_testflight_public_settings_only_reach_unconditional_upload
    ci = I.parse(File.read(File.expand_path("../#{I::CI}", __dir__)))
      .transform_keys { |key| key == true ? "on" : key }
    release = ci["jobs"]["testflight"]
    check = ->(job, id = "testflight") { policy(ci.merge("jobs" => ci["jobs"].merge(id => job)), I::CI) }
    upload = release["steps"].find { |step| step["run"] == "bash scripts/testflight-upload.sh" }
    with_upload = ->(step) { release.merge("steps" => release["steps"].map { |s| s.equal?(upload) ? step : s }) }
    assert_empty check.call(release)
    %w[SUPABASE_URL SUPABASE_PUBLISHABLE_KEY ASC_APP_ID SENTRY_DSN].each do |name|
      assert_equal "${{ vars.#{name} }}", upload["env"][name]
      refute_empty check.call(with_upload.call(upload.merge("env" => upload["env"].except(name))))
    end
    # #338 outage: a readiness gate skipped every upload while the job stayed green.
    refute_empty check.call(with_upload.call(upload.merge("if" => "steps.ready.outputs.ready == 'true'")))
    copy = { "COPY" => "${{ vars.SUPABASE_URL }}" }
    refute_empty check.call(release.merge("env" => copy))
    refute_empty check.call(release.merge("steps" => release["steps"] + [{ "env" => copy, "run" => "true" }]))
    refute_empty check.call(ci["jobs"]["ci-ios"].merge("env" => copy), "ci-ios")
    refute_empty policy(ci.merge("env" => { "COPY" => "${{ toJSON(vars) }}" }), I::CI)
  end

  def test_symbols_go_to_sentry_after_the_release_and_never_fail_it
    ci = I.parse(File.read(File.expand_path("../#{I::CI}", __dir__))).transform_keys { |key| key == true ? "on" : key }
    release = ci["jobs"]["testflight"]
    check = ->(job, id = "testflight") { policy(ci.merge("jobs" => ci["jobs"].merge(id => job)), I::CI) }
    symbols = release["steps"].find { |s| s["run"] == "bash scripts/upload-symbols.sh" }
    with = ->(step) { release.merge("steps" => release["steps"].map { |s| s.equal?(symbols) ? step : s }) }
    assert_empty check.call(release)
    refute_empty check.call(with.call(symbols.except("continue-on-error")))
    refute_empty check.call(with.call(symbols.merge("run" => "env")))
    refute_empty check.call(with.call(symbols.merge("env" => symbols["env"].merge("KEY" => "${{ secrets.ASC_KEY_P8 }}"))))
    refute_empty check.call(release.merge("steps" => [symbols, *(release["steps"] - [symbols])]))
    key = I::DELETE_KEY
    refute_empty check.call(release.merge("steps" => release["steps"] - [key]))
    refute_empty check.call(release.merge("steps" => release["steps"] - [key] + [key]))
    refute_empty check.call(release.merge("steps" => release["steps"].map { |s| s == key ? key.except("if") : s }))
    token = { "env" => { "T" => "${{ secrets.SENTRY_AUTH_TOKEN }}" } }
    refute_empty check.call(ci["jobs"]["ci-ios-test"].merge(token), "ci-ios-test")
    refute_empty check.call(release.merge("steps" => release["steps"] + [token.merge("run" => "true")]))
  end

  def test_external_group_job_keeps_apples_key_in_one_fixed_step
    flow = I.parse(File.read(File.expand_path("../#{I::EXTERNAL}", __dir__))).transform_keys { |key| key == true ? "on" : key }
    job = flow["jobs"]["send"]
    check = ->(change) { policy(flow.merge("jobs" => { "send" => job.merge(change) }), I::EXTERNAL) }
    checkout, send, tell = job["steps"]
    assert_empty check.call({})
    [{ "runs-on" => "xcode-27" }, { "environment" => "factory" }, { "if" => "true" }, { "if" => "github.ref == 'refs/heads/main'" },
     { "env" => { "GH_TOKEN" => "${{ github.token }}" } }, { "env" => { "PYTHONPATH" => "elsewhere" } },
     { "steps" => [checkout, send, tell.merge("env" => tell["env"].merge("STATE" => "${{ github.event.workflow_run.head_branch }}"))] },
     { "permissions" => job["permissions"].merge("actions" => "write") },
     { "steps" => [checkout, send, tell.merge("env" => tell["env"].merge("KEY" => "${{ secrets.ASC_KEY_P8 }}"))] },
     { "steps" => [checkout, send.merge("env" => send["env"].merge("GH_TOKEN" => "${{ github.token }}")), tell] },
     { "steps" => [checkout, send.merge("run" => "#{send['run']}; env"), tell] },
     { "steps" => [checkout.merge("with" => checkout["with"].merge("ref" => "${{ github.event.workflow_run.head_sha }}")), send, tell] },
     { "steps" => [*job["steps"], { "run" => "true" }] }].each { |change| refute_empty check.call(change), change.keys.first }
    [{ "on" => flow["on"].merge("push" => { "branches" => ["main"] }) }, { "on" => flow["on"].merge("workflow_run" => { "workflows" => ["CI"] }) },
     { "env" => { "GH_TOKEN" => "${{ github.token }}" } },
     { "concurrency" => { "group" => "testflight-external", "cancel-in-progress" => true } }].each do |change|
      refute_empty policy(flow.merge(change), I::EXTERNAL), change.keys.first
    end
  end

  def test_testflight_builds_only_the_pinned_pickers_commit
    # Owner 2026-12-22: the job that gets a Mac uploads the newest tested app commit (ci_flow.py latest).
    ci = I.parse(File.read(File.expand_path("../#{I::CI}", __dir__)))
      .transform_keys { |key| key == true ? "on" : key }
    release = ci["jobs"]["testflight"]
    check = ->(job, id = "testflight") { policy(ci.merge("jobs" => ci["jobs"].merge(id => job)), I::CI) }
    steps = ->(list) { release.merge("steps" => list) }
    pick = release["steps"].index { |s| s["id"] == "target" }
    built = release["steps"].index { |s| s.dig("with", "ref") == I::TESTFLIGHT_REF }
    assert_empty check.call(release)
    assert_operator pick, :<, built
    refute_empty check.call(steps.call(release["steps"].reject { |s| s["id"] == "target" }))
    refute_empty check.call(steps.call(release["steps"].map { |s| s["id"] == "target" ? s.merge("run" => "echo sha=$X >> \"$GITHUB_OUTPUT\"") : s }))
    refute_empty check.call(steps.call(release["steps"].map { |s| s["id"] == "target" ? s.merge("if" => "false") : s }))
    late = release["steps"].reject { |s| s["id"] == "target" }
    late.insert(late.index { |s| s.dig("with", "ref") == I::TESTFLIGHT_REF } + 1, release["steps"][pick])
    refute_empty check.call(steps.call(late))  # Picker after the checkout it names.
    other = ci["jobs"]["ci-ios"]
    refute_empty check.call(other.merge("steps" => [release["steps"][pick], release["steps"][built]] + other["steps"][1..]), "ci-ios")
  end

  def test_builder_restart_holds_only_the_start_token_and_only_on_main
    path = File.expand_path("../#{I::CONTROLLER}", __dir__)
    flow = YAML.safe_load(File.read(path), aliases: false).transform_keys { |key| key == true ? "on" : key }
    job = flow["jobs"]["builder-restart"]
    check = ->(change) { policy(flow.merge("jobs" => flow["jobs"].merge("builder-restart" => job.merge(change)))) }
    assert_empty check.call({})
    [["environment", "factory-write"], ["environment", nil], ["if", job["if"].sub("github.ref == 'refs/heads/main'", "true")],
     ["runs-on", "self-hosted"], ["permissions", { "contents" => "write" }],
     ["steps", job["steps"] + [{ "run" => "echo", "env" => { "T" => "${{ secrets.FACTORY_APP_PRIVATE_KEY }}" } }]],
     ["steps", job["steps"] + [{ "uses" => "actions/checkout@#{SHA}", "with" => { "ref" => "${{ github.head_ref }}" } }]]].each do |key, value|
      refute_empty check.call(key => value), "#{key}: #{value}"
    end
  end

  def test_mac_builder_keeps_the_write_token_off_the_mac_and_starts_only_for_the_owner
    path = File.expand_path("../.github/workflows/mac-builder.yml", __dir__)
    flow = YAML.safe_load(File.read(path), aliases: false).transform_keys { |key| key == true ? "on" : key }
    check = lambda do |id, change|
      policy(flow.merge("jobs" => flow["jobs"].merge(id => flow["jobs"][id].merge(change))), I::BUILDER)
    end
    assert_empty check.call("build", {})
    flow["jobs"].each_key { |id| refute_empty check.call(id, "if" => "github.ref == 'refs/heads/main'") }
    refute_empty check.call("build", "permissions" => { "contents" => "write" })
    [["start", "permissions", { "contents" => "write" }], ["start", "runs-on", "xcode-27"], ["build", "needs", nil], ["push", "needs", "build"],
     ["open", "needs", "push"], ["push", "permissions", { "contents" => "write", "issues" => "write", "pull-requests" => "read" }]].each { |id, key, value| refute_empty check.call(id, key => value) }
    %w[FACTORY_PRIVACY_DENYLIST ASC_KEY_P8].each do |name|
      step = { "run" => "echo", "env" => { "T" => "${{ secrets.#{name} }}" } }
      refute_empty check.call("build", "steps" => flow["jobs"]["build"]["steps"] + [step])
    end
    result = flow["jobs"]["push"]["steps"].find { |step| step["uses"]&.include?("download-artifact") }
    other = result.merge("with" => result["with"].merge("run-id" => "1"))
    refute_empty check.call("push", "steps" => [other])
    # Its words on a build that gave up: the factory's bot, comments only, no other job for them.
    [["permissions", { "contents" => "write", "issues" => "write", "pull-requests" => "write" }], ["needs", "build"],
     ["runs-on", "xcode-27"], ["environment", "factory-write"]].each { |key, value| refute_empty check.call("say", key => value) }
    # The App's token opens pull requests and does nothing else.
    steps = flow["jobs"]["open"]["steps"]
    token = steps.find { |step| step["uses"]&.start_with?(I::APP_TOKEN) }
    [["permission-contents", "write"], ["permission-issues", "write"], ["permission-workflows", "write"], ["permission-pull-requests", ""],
     ["permission-pull-requests", nil], ["permission-pull-requests", "read"]].each do |scope, value|
      refute_empty check.call("open", "steps" => [token.merge("with" => token["with"].merge(scope => value))])
    end
    refute_empty check.call("open", "permissions" => { "contents" => "write" })
    refute_empty check.call("open", "steps" => steps + [result])
    refute_empty check.call("push", "environment" => "factory-write", "steps" => flow["jobs"]["push"]["steps"] + [token])
    refute_empty check.call("build", "steps" => flow["jobs"]["build"]["steps"] + [token])
  end

  def test_codeql_swift_rides_nightly_build_without_write_token
    ci = YAML.safe_load(File.read(File.expand_path("../.github/workflows/ci.yml", __dir__)), aliases: false)
      .transform_keys { |key| key == true ? "on" : key }
    build = ci["jobs"]["build"]
    check = ->(job) { policy(ci.merge("jobs" => ci["jobs"].merge("build" => job)), I::CI) }
    assert_empty check.call(build)
    analyze = build["steps"].find { |step| step["uses"]&.include?("codeql-action/analyze") }
    # Owner 2026-12-18 Mac budget: the nightly main dispatch, not every push.
    assert_equal ["never", "github.event_name == 'workflow_dispatch'"], [analyze.dig("with", "upload"), analyze["if"]]
    refute_empty check.call(build.merge("permissions" => { "contents" => "read", "security-events" => "write" }))
    refute ci["jobs"].key?("codeql-swift")
  end

  def test_testflight_uploads_only_a_tested_tree
    ci = YAML.safe_load(File.read(File.expand_path("../.github/workflows/ci.yml", __dir__)), aliases: false)
      .transform_keys { |key| key == true ? "on" : key }
    release, ios = ci["jobs"]["testflight"], ci["jobs"]["ci-ios"]
    # Proven by the own round of every PR in the push (owner 2026-12-26), never waiting on the main full suite.
    assert_equal %w[proof], release["needs"]
    # Owner, #79 comment 7904776029: skip only on an explicit app=false (no shipped path changed); doubt uploads.
    assert release["if"].end_with?("&& needs.proof.outputs.tested == 'true' && needs.proof.outputs.app != 'false'")
    assert_equal({ "actions" => "read", "contents" => "read" }, ci["jobs"]["proof"]["permissions"])
    assert_includes ios["if"], "needs.paths.outputs.skip != 'true'"
    assert_equal({ "actions" => "read", "contents" => "read", "pull-requests" => "read" }, ci["jobs"]["paths"]["permissions"])
  end

  def test_sparse_checkout_only_for_generated_gh_aw_runs
    sparse = { "persist-credentials" => false, "sparse-checkout" => ".github\n", "sparse-checkout-cone-mode" => true }
    job = { "runs-on" => "ubuntu-latest", "environment" => "factory", "permissions" => { "contents" => "read" },
            "steps" => [{ "uses" => "actions/checkout@#{SHA}", "with" => sparse }] }
    w = { "on" => { "workflow_dispatch" => nil }, "permissions" => {}, "jobs" => { "activation" => job } }
    assert_empty policy(w, I::REVIEW)
    refute_empty policy(w, ".github/workflows/other.yml")
  end

  def test_only_the_mockups_may_stay_out_of_a_checkout_and_never_of_a_scan
    lean = { "ref" => "main", "persist-credentials" => false, "sparse-checkout" => "/*\n!/docs/design/mockups/",
             "sparse-checkout-cone-mode" => false }
    check = lambda do |with, id = "probe"|
      policy(workflow({ "if" => I::MAIN, "runs-on" => "ubuntu-24.04", "environment" => id == "privacy" ? "factory" : nil,
                        "steps" => [{ "uses" => "actions/checkout@#{SHA}", "with" => with }] }.compact, id))
    end
    assert_empty check.call(lean)
    assert_empty check.call(lean.except("sparse-checkout", "sparse-checkout-cone-mode"), "privacy")
    assert_equal ["#{I::CONTROLLER}: untrusted checkout"], check.call(lean, "privacy")
    [{ "ref" => "${{ github.head_ref }}" }, { "persist-credentials" => true }, { "sparse-checkout" => "/*\n!/scripts/" },
     { "sparse-checkout-cone-mode" => true }, { "fetch-depth" => 0 }, { "filter" => "tree:0" }].each do |change|
      assert_equal ["#{I::CONTROLLER}: untrusted checkout"], check.call(lean.merge(change)), change
    end
    assert_equal ["#{I::CONTROLLER}: untrusted checkout"], check.call(lean.except("sparse-checkout-cone-mode"))
    other = { "runs-on" => "ubuntu-24.04", "environment" => "factory", "steps" => [{ "uses" => "actions/checkout@#{SHA}", "with" => lean }] }
    assert_equal [".github/workflows/other.yml: untrusted checkout"],
                 policy(workflow(other, "probe", "workflow_dispatch"), ".github/workflows/other.yml")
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

  def test_app_key_is_only_a_mint_input_with_a_bounded_scope
    key = "${{ secrets.FACTORY_APP_PRIVATE_KEY }}"
    options = { "private-key" => key, "client-id" => "${{ vars.FACTORY_APP_CLIENT_ID }}", "owner" => "${{ github.repository_owner }}",
                "repositories" => "${{ github.event.repository.name || '!' }}", "permission-contents" => "write" }
    step = { "uses" => "actions/create-github-app-token@#{SHA}", "with" => options }
    j = { "runs-on" => "ubuntu-latest", "environment" => "factory-write", "if" => I::MAIN, "steps" => [step] }
    assert_empty policy(workflow(j, "privacy-revert"))
    refute_empty policy(workflow(j, "privacy"))
    options["permission-issues"] = "write"
    assert_empty policy(workflow(j, "privacy-revert"))
    refute_empty policy(workflow(j, "enable"))
    options.delete("permission-issues")
    options["permission-checks"] = "write"
    refute_empty policy(workflow(j, "privacy-revert"))
    options.delete("permission-checks")
    step["env"] = { "COPY" => key }
    refute_empty policy(workflow(j, "privacy-revert"))
  end

  def test_project_sync_app_token_reads_repo_and_writes_only_projects
    text = File.read(File.expand_path("../#{I::PROJECT}", __dir__))
    assert_empty I.validate(I::PROJECT, text, VERIFIED)
    ["permission-issues: read\n", "permission-actions: read\n"].each do |line|
      widened = text.sub(line, line.sub("read", "write"))
      refute_equal text, widened
      refute_empty I.validate(I::PROJECT, widened, VERIFIED)
    end
    widened = text.sub("permission-issues: read\n", "permission-issues: read\n          permission-contents: write\n")
    refute_empty I.validate(I::PROJECT, widened, VERIFIED)
    refute_empty I.validate(I::PROJECT, text.sub("organization-projects: write", "organization-projects: admin"), VERIFIED)
    refute_empty I.validate(I::CONTROLLER, text, VERIFIED)
  end

  def test_writer_app_issues_scope_only_for_controller_canary
    text = File.read(File.expand_path("../#{I::CONTROLLER}", __dir__))
    assert_empty I.validate(I::CONTROLLER, text, VERIFIED)
    widened = text.sub("permission-workflows: write\n", "permission-workflows: write\n          permission-issues: write\n")
    refute_equal text, widened
    refute_empty I.validate(I::CONTROLLER, widened, VERIFIED)
  end

  def test_controller_checkout_is_main_only
    job = { "if" => I::MAIN, "steps" => [{ "uses" => "actions/checkout@#{SHA}",
            "with" => { "ref" => "main", "persist-credentials" => false } }] }
    w = workflow(job, "probe", "workflow_dispatch")
    assert_empty policy(w, I::CONTROLLER)
    ["${{ inputs.dry_run && github.workflow_sha || 'main' }}", "${{ github.workflow_sha }}"].each do |ref|
      job["steps"][0]["with"]["ref"] = ref
      refute_empty policy(w, I::CONTROLLER)
    end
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
    gate = { "needs" => %w[ci-ios-test], "if" => "always()", "steps" => [{ "run" => "test success = success" }] }
    shard = { "steps" => [{ "run" => "echo shard" }] }
    sharded = w.merge("jobs" => w["jobs"].merge("ci-ios" => gate, "ci-ios-test" => shard))
    assert_empty policy(sharded, I::CI)
    [{ "continue-on-error" => true }, { "strategy" => { "matrix" => { "x" => [1] } } }].each do |change|
      refute_empty policy(sharded.merge("jobs" => sharded["jobs"].merge("ci-ios-test" => shard.merge(change))), I::CI)
    end
    refute_empty policy(sharded.merge("jobs" => sharded["jobs"].except("ci-ios-test")), I::CI)
  end
end
