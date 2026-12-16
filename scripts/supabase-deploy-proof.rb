# frozen_string_literal: true

require "json"
require "net/http"

module SupabaseDeployProof
  EXPECTED = {
    "device-background" => %w[400 BadDeviceToken], "device-widgets" => %w[400 BadDeviceToken],
    "device-liveactivity" => %w[400 BadDeviceToken], "channel-create" => %w[201 -],
    "channel-broadcast" => %w[200 -], "channel-delete" => %w[204 -], "siwa-client-secret" => %w[400 invalid_grant]
  }.freeze
  REASONS = %w[
    - BadDeviceToken BadTopic DeviceTokenNotForTopic TopicDisallowed BadChannelId BadRequest BadPushType
    ExpiredProviderToken Forbidden InvalidProviderToken MissingProviderToken Unregistered TooManyProviderTokenUpdates
    TooManyRequests InternalServerError ServiceUnavailable Shutdown invalid_grant invalid_client invalid_request
    unauthorized_client unsupported_grant_type UnknownReason RequestFailed MissingChannelID Skipped
    APPLE_TEAM_ID APNS_KEY_ID APNS_PRIVATE_KEY SIWA_KEY_ID SIWA_PRIVATE_KEY SUPABASE_URL
  ].freeze

  def self.report(status, body)
    lines = body.lines(chomp: true)
    passed = status == "200" && lines.size == EXPECTED.size
    EXPECTED.each_with_index do |(name, pair), index|
      match = /\A#{Regexp.escape(name)} (0|[1-5]\d\d) ([\w-]+) (\d{1,6})\z/.match(lines[index].to_s)
      unless match && REASONS.include?(match[2])
        puts "#{name} 0 InvalidResponse 0 FAIL"
        passed = false
        next
      end
      matches = match.captures.take(2) == pair
      puts "#{name} #{match[1]} #{match[2]} #{match[3]} #{matches ? 'PASS' : 'FAIL'}"
      passed = false unless matches
    end
    passed
  end

  def self.request(host, message)
    # Never follow redirects with credentials, or retry a channel-creating POST.
    Net::HTTP.start(host, 443, use_ssl: true, open_timeout: 10, read_timeout: 120) { |http| http.request(message) }
  end

  def self.run
    ref = ENV.fetch("SUPABASE_PROJECT_ID")
    return false unless /\A[a-z]{20}\z/.match?(ref)
    lookup = Net::HTTP::Get.new("/v1/projects/#{ref}/api-keys?reveal=true")
    lookup["Authorization"] = ["Bearer", ENV.fetch("SUPABASE_ACCESS_TOKEN")].join(" ")
    keys = request("api.supabase.com", lookup)
    abort "Could not read the project secret key." unless keys.code == "200"
    key = JSON.parse(keys.body).filter_map { |row| row["api_key"] if row["type"] == "secret" }
              .find { |candidate| /\Asb_secret_[A-Za-z0-9_-]+\z/.match?(candidate) }
    abort "Project secret key missing." unless key
    puts "::add-mask::#{key}"
    $stdout.flush
    probe = Net::HTTP::Post.new("/functions/v1/apns-selftest")
    probe["apikey"] = key
    response = request("#{ref}.supabase.co", probe)
    report(response.code, response.body.to_s)
  end
end

if __FILE__ == $PROGRAM_NAME
  begin
    abort "APNs self-test failed." unless SupabaseDeployProof.run
  rescue StandardError
    # HTTP and JSON errors can contain credential material. Never log them.
    abort "Supabase self-test request failed."
  end
end
