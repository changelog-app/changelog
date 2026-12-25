# frozen_string_literal: true

require "json"
require "yaml"

# Roles pin a model family; `families` holds each family's pinned version (owner 2026-12-17: always latest; the
# daily resolver bumps it). Workflows must match the resolved models.
module FactoryModels
  ROLES = %w[planner plan_critic threat_detection implementer implementer_sensitive build_critic final_critic dependabot qa_agent qa_judge designer].freeze
  # Cross-family pairs: Opus plans, Astra attacks the plan; GPT builds, Sonnet critiques the build. No cheap tiers.
  FAMILIES = {
    "opus" => /\Aclaude-opus-\d+(?:\.\d+)*\z/, "sonnet" => /\Aclaude-sonnet-\d+(?:\.\d+)*\z/,
    "astra" => /\Agpt-\d+(?:\.\d+)*-astra\z/, "sol" => /\Agpt-\d+(?:\.\d+)*-sol\z/
  }.freeze
  ROLE = /\A(#{FAMILIES.keys.join("|")})(\?effort=(?:low|medium|high))?\z/
  PIN = /^(\s*model: )(\S+)$/
  # factory-review runs two roles from one workflow: the last review in mode `last`, else the build critic.
  EITHER = /^(\s*model: \$\{\{ inputs\.mode == 'last' && ')([^']+)(' \|\| ')([^']+)(' \}\})$/
  # Workflow file => role => where the model is pinned.
  PINS = {
    "factory-planner.md" => { "planner" => "engine", "threat_detection" => "detector", "plan_critic" => "plan-critic" },
    "factory-review.md" => { "build_critic" => "engine", "final_critic" => "engine-last", "threat_detection" => "detector" },
    # Coordinator 2026-12-16: diagnose before stall uses the build critic's model.
    "factory-diagnose.md" => { "build_critic" => "engine", "threat_detection" => "detector" },
    "factory-qa-judge.md" => { "qa_judge" => "engine", "threat_detection" => "detector" }
  }.freeze

  def self.config(path)
    config = YAML.safe_load_file(path, aliases: false)
    families, roles = config.values_at("families", "roles") if config.is_a?(Hash) && config.keys == %w[families roles]
    raise ArgumentError, "invalid model configuration" unless families.is_a?(Hash) &&
      families.keys.sort == FAMILIES.keys.sort && families.all? { |f, m| m.is_a?(String) && FAMILIES[f].match?(m) } &&
      roles.is_a?(Hash) && roles.keys.sort == ROLES.sort && roles.values.all? { |r| r.is_a?(String) && ROLE.match?(r) }
    [families, roles]
  end

  def self.load(path)
    families, roles = config(path)
    roles.transform_values { |r| ROLE.match(r).then { |m| families.fetch(m[1]) + m[2].to_s } }
  end

  def self.family(model)
    FAMILIES.find { |_, pattern| pattern.match?(model.sub(/\?.*\z/, "")) }&.first
  end

  # Rewrites the families block in place; text edit keeps the comments.
  def self.set(path, changes)
    families, = config(path)
    raise ArgumentError, "invalid family change" unless changes.is_a?(Hash) &&
      changes.all? { |f, m| families.key?(f) && m.is_a?(String) && FAMILIES[f].match?(m) }
    text = changes.reduce(File.read(path)) do |out, (f, m)|
      out.sub(/^  #{f}: #{Regexp.escape(families[f])}$/) { "  #{f}: #{m}" }
    end
    File.write(path, text)
    raise ArgumentError, "family change did not apply" unless config(path).first == families.merge(changes)
  end

  # Regenerates every workflow model line from the families.
  def self.write(path, root)
    families, = config(path)
    PINS.each_key do |file|
      target = File.join(root, ".github/workflows", file)
      newest = lambda do |model|
        name = family(model)
        raise ArgumentError, "#{file}: model outside every family" unless name
        families.fetch(name) + model[/\?.*\z/].to_s
      end
      text = File.read(target).gsub(EITHER) do |line|
        m = EITHER.match(line)
        [m[1], newest.call(m[2]), m[3], newest.call(m[4]), m[5]].join
      end
      text = text.gsub(PIN) do |line|
        m = PIN.match(line)
        m[1] + newest.call(m[2])
      end
      File.write(target, text)
    end
    errors = check(load(path), root)
    raise ArgumentError, errors.join("\n") unless errors.empty?
  end

  def self.pinned(text)
    match = text.match(/\A---\s*\n(.*?)\n---\s*\n/m)
    raise ArgumentError, "missing frontmatter" unless match
    data = YAML.safe_load(match[1], aliases: false)
    raise ArgumentError, "model routing must be disabled" unless data["model-routing"] == false
    agents = text.scan(/^## agent: `([a-z][a-z0-9_-]*)`\n---\n(.*?)\n---\n/m).to_h do |name, front|
      [name, YAML.safe_load(front, aliases: false)["model"]]
    end
    engine = data.dig("engine", "model")
    either = EITHER.match("model: #{engine}")
    { "engine" => either ? either[4] : engine, "engine-last" => either && either[2], "detector" => data.dig("safe-outputs", "threat-detection", "model") }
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
    path = ARGV.fetch(0)
    case ARGV[1]
    when "--check"
      errors = FactoryModels.check(FactoryModels.load(path), ARGV.fetch(2, "."))
      warn(errors.join("\n")) unless errors.empty?
      exit(errors.empty? ? 0 : 1)
    when "--families" then puts JSON.generate(FactoryModels.config(path).first)
    when "--set" then FactoryModels.set(path, JSON.parse(ARGV.fetch(2)))
    when "--write" then FactoryModels.write(path, ARGV.fetch(2, "."))
    else puts FactoryModels.load(path).fetch(ARGV.fetch(1))
    end
  rescue ArgumentError, KeyError, JSON::ParserError, Psych::Exception, Errno::ENOENT => e
    warn(e.is_a?(ArgumentError) && e.message.start_with?("factory-") ? e.message : "Invalid factory model policy.")
    exit 1
  end
end
