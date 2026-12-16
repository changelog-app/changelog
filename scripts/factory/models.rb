# frozen_string_literal: true

require "yaml"

# One pinned model per factory role; workflows must match the policy file.
module FactoryModels
  ROLES = %w[planner plan_critic threat_detection implementer implementer_sensitive build_critic dependabot qa_agent qa_judge].freeze
  MODEL = /\A[a-z0-9][a-z0-9.-]{0,63}(?:\?effort=(?:low|medium|high))?\z/
  # Workflow file => role => where the model is pinned.
  PINS = {
    "factory-planner.md" => { "planner" => "engine", "threat_detection" => "detector", "plan_critic" => "plan-critic" },
    "factory-review.md" => { "build_critic" => "engine", "threat_detection" => "detector" },
    # Coordinator 2026-12-16: diagnose before stall uses the build critic's model.
    "factory-diagnose.md" => { "build_critic" => "engine", "threat_detection" => "detector" },
    "factory-qa-judge.md" => { "qa_judge" => "engine", "threat_detection" => "detector" }
  }.freeze

  def self.load(path)
    config = YAML.safe_load_file(path, aliases: false)
    roles = config.is_a?(Hash) && config.keys == ["roles"] ? config["roles"] : nil
    raise ArgumentError, "invalid model configuration" unless roles.is_a?(Hash) && roles.keys.sort == ROLES.sort &&
      roles.values.all? { |model| model.is_a?(String) && MODEL.match?(model) }
    roles
  end

  def self.pinned(text)
    match = text.match(/\A---\s*\n(.*?)\n---\s*\n/m)
    raise ArgumentError, "missing frontmatter" unless match
    data = YAML.safe_load(match[1], aliases: false)
    raise ArgumentError, "model routing must be disabled" unless data["model-routing"] == false
    agents = text.scan(/^## agent: `([a-z][a-z0-9_-]*)`\n---\n(.*?)\n---\n/m).to_h do |name, front|
      [name, YAML.safe_load(front, aliases: false)["model"]]
    end
    { "engine" => data.dig("engine", "model"), "detector" => data.dig("safe-outputs", "threat-detection", "model") }
      .merge(agents)
  end

  def self.check(roles, root)
    PINS.flat_map do |file, pins|
      found = pinned(File.read(File.join(root, ".github/workflows", file)))
      pins.filter_map { |role, key| "#{file}: #{key} must be #{roles[role]}" unless found[key] == roles[role] }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    roles = FactoryModels.load(ARGV.fetch(0))
    if ARGV[1] == "--check"
      errors = FactoryModels.check(roles, ARGV.fetch(2, "."))
      warn(errors.join("\n")) unless errors.empty?
      exit(errors.empty? ? 0 : 1)
    end
    puts roles.fetch(ARGV.fetch(1))
  rescue ArgumentError, KeyError, Psych::Exception, Errno::ENOENT
    warn "Invalid factory model policy."
    exit 1
  end
end
