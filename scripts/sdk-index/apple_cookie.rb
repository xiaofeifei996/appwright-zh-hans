# frozen_string_literal: true

# Mint the cookie that authorizes download.developer.apple.com and exec a command with it.
#
# Not run directly: scripts/sdk-index/with-apple-cookie wraps it in `op run` (which resolves
# FASTLANE_SESSION from an op:// reference) and in the blackpaw-fastlane bundle (http-cookie).
#
# Method (xcodes'): POST the Developer Downloads list (listDownloads.action) with the session
# cookies from FASTLANE_SESSION. A 200 sets ADCDownloadAuth (+ DSESSIONID); with myacinfo from the
# session they authorize the .xip. The result goes to the command as APPLE_DOWNLOAD_COOKIE, a
# `Cookie:` header value. It lives only in that environment: never argv, never printed, never on
# disk, and no error message here contains a cookie value (names and HTTP status only).
#
# The session counts as expired on a non-200, and also on a 200 whose JSON body carries a non-zero
# resultCode (Apple answers an expired session with HTTP 200, no Set-Cookie and resultCode 1100,
# "Your session has expired. Please log in."). A body that is not JSON leaves a 200 as success and
# the cookie check decides. Only resultCode and a short resultString are ever read from the body.
# Expired: run `refresh_session` once (it writes the new session back to 1Password) and re-run the
# wrapper once so `op run` resolves the new session. A second expired result fails; there is no
# retry loop.
require 'http/cookie'
require 'json'
require 'net/http'
require 'open3'
require 'uri'
require 'yaml'
require_relative 'fastlane_checkout'

module AppleCookie
  LIST_DOWNLOADS = 'https://developer.apple.com/services-account/QH65B2/downloadws/listDownloads.action'
  DOWNLOAD_HOST_URI = URI('https://download.developer.apple.com/')
  # Sent in this order. DSESSIONID is sent when the jar scopes it to the download host.
  DOWNLOAD_COOKIE_NAMES = %w[myacinfo DSESSIONID ADCDownloadAuth].freeze
  REQUIRED_COOKIE_NAMES = %w[myacinfo ADCDownloadAuth].freeze
  SESSION_ENV = 'FASTLANE_SESSION'
  COOKIE_ENV = 'APPLE_DOWNLOAD_COOKIE'
  INNER_ENV = 'WITH_APPLE_COOKIE_INNER'
  REFRESHED_ENV = 'WITH_APPLE_COOKIE_REFRESHED'
  SELF_ENV = 'WITH_APPLE_COOKIE_SELF'
  REQUEST_TIMEOUT = 30
  USER_AGENT = 'Appwright-sdk-index'

  class Error < StandardError; end
  class SessionError < Error; end
  class MissingCookies < Error; end
  class MintFailed < Error; end
  class UsageError < Error; end

  # Where the session lives in 1Password: the job's dedicated vault. Other vaults/items by env.
  Config = Data.define(:vault, :item, :field) do
    def self.from_env(env)
      new(vault: env.fetch('APPLE_OP_VAULT', 'appwright-sdk-index'),
          item: env.fetch('APPLE_OP_ITEM', 'Apple'),
          field: env.fetch('APPLE_OP_FIELD', 'FASTLANE_SESSION'))
    end

    def ref = "op://#{vault}/#{item}/#{field}"
  end

  # FASTLANE_SESSION is a single-line YAML dump of HTTP::Cookie objects ("\n" escaped as backslash-n).
  def self.parse_session(raw)
    raise SessionError, "#{SESSION_ENV} is not set (run under op run)" if raw.to_s.strip.empty?

    cookies = YAML.safe_load(raw.gsub('\\n', "\n"), permitted_classes: [HTTP::Cookie, Time], aliases: true)
    raise SessionError, "#{SESSION_ENV} is not a cookie list" unless cookies.is_a?(Array) && cookies.all?(HTTP::Cookie)

    cookies
  rescue Psych::Exception
    raise SessionError, "#{SESSION_ENV} is not valid YAML" # Psych's own message would echo the content
  end

  def self.load_jar(cookies)
    HTTP::CookieJar.new.tap { |jar| cookies.each { |c| jar.add(c) } }
  end

  # The Cookie header value for the download host: only the allowlisted names the jar scopes to it.
  def self.download_cookie_header(jar, uri = DOWNLOAD_HOST_URI)
    have = jar.cookies(uri).select { |c| DOWNLOAD_COOKIE_NAMES.include?(c.name) }
    missing = REQUIRED_COOKIE_NAMES - have.map(&:name)
    raise MissingCookies, "no valid #{missing.join(', ')} cookie for #{uri.host}" unless missing.empty?

    have.sort_by { |c| DOWNLOAD_COOKIE_NAMES.index(c.name) }.map { |c| "#{c.name}=#{c.value}" }.join('; ')
  end

  RESULT_STRING_MAX = 80

  # What listDownloads said: HTTP status plus the body's resultCode/resultString (nil if absent).
  Outcome = Data.define(:status, :result_code, :result_string) do
    def expired? = status != '200' || (!result_code.nil? && result_code != 0)

    # Names and statuses only, safe to log.
    def describe = ["HTTP #{status}", (result_code.nil? ? nil : "resultCode #{result_code}"),
                    (result_string && "(#{result_string})")].compact.join(' ')
  end

  # POST listDownloads; unless the session is expired the response's cookies join the jar.
  def self.mint(jar, poster: method(:post_list_downloads))
    uri = URI(LIST_DOWNLOADS)
    res = poster.call(uri, HTTP::Cookie.cookie_value(jar.cookies(uri)))
    out = Outcome.new(status: res.code, result_code: res.result_code, result_string: res.result_string)
    res.set_cookies.each { |c| jar.parse(c, uri) } unless out.expired?
    out
  end

  Response = Struct.new(:code, :set_cookies, :result_code, :result_string)

  # [resultCode, resultString] from a listDownloads body; [nil, nil] unless it is a JSON object with an
  # integer (or integer-string) resultCode. The string is trimmed and stripped of control characters.
  def self.parse_result(body)
    data = JSON.parse(body.to_s)
    return [nil, nil] unless data.is_a?(Hash)

    code = normalize_result_code(data['resultCode'])
    return [nil, nil] if code.nil?

    str = data['resultString']
    [code, str.is_a?(String) ? str.gsub(/[[:cntrl:]]/, ' ').strip[0, RESULT_STRING_MAX] : nil]
  rescue JSON::ParserError
    [nil, nil]
  end

  # An Integer, or a string of digits (Apple has sent either) as one; anything else is nil.
  def self.normalize_result_code(raw)
    return raw if raw.is_a?(Integer)

    raw.is_a?(String) && raw.match?(/\A-?\d+\z/) ? Integer(raw, 10) : nil
  end

  def self.post_list_downloads(uri, cookie_header)
    req = Net::HTTP::Post.new(uri)
    req['Cookie'] = cookie_header
    req['User-Agent'] = USER_AGENT
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: REQUEST_TIMEOUT, read_timeout: REQUEST_TIMEOUT) do |http|
      http.request(req)
    end
    Response.new(res.code, res.get_fields('set-cookie') || [], *parse_result(res.body))
  rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => e
    raise MintFailed, "listDownloads request failed (#{e.class})"
  end

  # Env changes (nil unsets) for the command the cookie is for.
  def self.child_env(cookie)
    { COOKIE_ENV => cookie, SESSION_ENV => nil, INNER_ENV => nil, REFRESHED_ENV => nil, SELF_ENV => nil,
      'FASTLANE_USER' => nil, 'SMS_NUMBER' => nil }
  end

  def self.run(env:, argv:, poster: method(:post_list_downloads), refresher: method(:refresh_session),
               execer: method(:exec_command), log: ->(_m) {})
    raise UsageError, 'usage: with-apple-cookie <command> [args…]' if argv.empty?

    jar = load_jar(parse_session(env[SESSION_ENV]))
    outcome = mint(jar, poster: poster)
    if outcome.expired?
      raise MintFailed, "listDownloads returned #{outcome.describe} again after refresh_session" if env[REFRESHED_ENV]

      log.call("listDownloads returned #{outcome.describe}: refreshing the Apple session once")
      refresher.call
      # Re-run the wrapper so `op run` resolves the session refresh_session just wrote.
      return execer.call({ REFRESHED_ENV => '1', INNER_ENV => nil, SESSION_ENV => nil },
                         [env.fetch(SELF_ENV, '').to_s, *argv])
    end
    header = download_cookie_header(jar)
    log.call("download cookie names: #{header.split('; ').map { |p| p.split('=', 2).first }.join(', ')}")
    execer.call(child_env(header), argv)
  end

  def self.exec_command(delta, argv)
    exec(delta, *argv)
  end

  # The pinned clone, re-checked right before its code runs.
  def self.verified_fastlane_path
    FastlaneCheckout.verify!(FastlaneCheckout.settings(ENV.to_h))
  rescue FastlaneCheckout::Error => e
    raise MintFailed, e.message
  end

  FASTLANE_LOCALE = { 'LANG' => 'en_US.UTF-8', 'LC_ALL' => 'en_US.UTF-8' }.freeze

  # The child gets the environment from before this process's `bundle exec` (Bundler.with_original_env),
  # not the bundled one: a nested `bundle` under RUBYOPT=-rbundler/setup cannot load the bundler
  # that BUNDLE_PATH holds (LoadError on .../bundler-X/lib/gems/bundler-X/exe/bundle). Unlike
  # with_unbundled_env this keeps the job's BUNDLE_PATH / BUNDLE_FROZEN, so the gems are found.
  def self.refresh_session(runner: Kernel.method(:system))
    fastlane = verified_fastlane_path
    env = FASTLANE_LOCALE.merge('BUNDLE_GEMFILE' => File.join(fastlane, 'Gemfile'))
    ok = in_original_env do
      runner.call(env, 'bundle', 'exec', 'fastlane', 'ios', 'refresh_session', chdir: fastlane, out: $stderr)
    end
    raise MintFailed, 'refresh_session failed' unless ok
  end

  def self.in_original_env(&block)
    defined?(Bundler) ? Bundler.with_original_env(&block) : block.call
  end

  def self.main(env: ENV, argv: ARGV)
    run(env: env.to_h, argv: argv, log: ->(m) { warn "with-apple-cookie: #{m}" })
  rescue Error => e
    warn "with-apple-cookie: #{e.message}"
    exit(e.is_a?(UsageError) ? 2 : 1)
  rescue SystemCallError => e
    warn "with-apple-cookie: cannot run #{argv.first.inspect} (#{e.class})"
    exit 127
  end
end

AppleCookie.main if $PROGRAM_NAME == __FILE__
