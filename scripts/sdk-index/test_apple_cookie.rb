# frozen_string_literal: true

# Tests for apple_cookie.rb: parsing, cookie selection and the refresh/retry flow. No network, no
# 1Password: the HTTP POST, the refresher and exec are injected fakes.
#
#   BUNDLE_GEMFILE=~/.leo/agents/blackpaw-fastlane/Gemfile bundle exec ruby scripts/sdk-index/test_apple_cookie.rb
require 'minitest/autorun'
require 'http/cookie'
require 'yaml'
require_relative 'apple_cookie'

SECRET = 'SECRET-COOKIE-VALUE'
FAR = Time.now + 86_400

def cookie(name, domain, value = SECRET, expires: FAR)
  HTTP::Cookie.new(name: name, value: "#{value}-#{name}", domain: domain, path: '/', for_domain: true, expires: expires)
end

# FASTLANE_SESSION: a single-line YAML dump of the cookies, "\n" escaped as backslash-n.
def session_string(cookies) = cookies.to_yaml.gsub("\n", '\\n')

SESSION_COOKIES = [cookie('myacinfo', 'apple.com'), cookie('DES1234', 'idmsa.apple.com'),
                   cookie('dqsid', 'appstoreconnect.apple.com')].freeze

Response = Struct.new(:code, :set_cookies, :result_code, :result_string)

class ConfigTest < Minitest::Test
  def test_defaults_to_the_dedicated_vaults_apple_item
    c = AppleCookie::Config.from_env({})
    assert_equal 'op://appwright-sdk-index/Apple/FASTLANE_SESSION', c.ref
  end

  def test_vault_item_and_field_come_from_the_environment
    c = AppleCookie::Config.from_env('APPLE_OP_VAULT' => 'sdk-index', 'APPLE_OP_ITEM' => 'apple', 'APPLE_OP_FIELD' => 'S')
    assert_equal 'op://sdk-index/apple/S', c.ref
  end
end

class ParseSessionTest < Minitest::Test
  def test_reads_the_single_line_yaml_dump
    names = AppleCookie.parse_session(session_string(SESSION_COOKIES)).map(&:name)
    assert_equal %w[myacinfo DES1234 dqsid], names
  end

  def test_rejects_a_missing_or_garbled_session_without_echoing_it
    [nil, '', '   '].each { |raw| assert_raises(AppleCookie::SessionError) { AppleCookie.parse_session(raw) } }
    e = assert_raises(AppleCookie::SessionError) { AppleCookie.parse_session("not: [yaml #{SECRET}") }
    refute_includes e.message, SECRET
    e = assert_raises(AppleCookie::SessionError) { AppleCookie.parse_session("--- 42\n") }
    refute_includes e.message, SECRET
  end
end

class SelectionTest < Minitest::Test
  DOWNLOAD = URI('https://download.developer.apple.com/Developer_Tools/Xcode_27.2/Xcode_27.2.xip')

  def jar_of(*cookies)
    HTTP::CookieJar.new.tap { |j| cookies.each { |c| j.add(c) } }
  end

  def test_sends_only_the_three_download_cookies_valid_for_the_host
    jar = jar_of(*SESSION_COOKIES, cookie('ADCDownloadAuth', 'apple.com'), cookie('DSESSIONID', 'apple.com'),
                 cookie('unrelated', 'apple.com'))
    header = AppleCookie.download_cookie_header(jar, DOWNLOAD)
    assert_equal %w[myacinfo DSESSIONID ADCDownloadAuth], header.split('; ').map { |p| p.split('=', 2).first }
    assert_includes header, "myacinfo=#{SECRET}-myacinfo"
  end

  def test_an_expired_cookie_is_not_sent_and_counts_as_missing
    jar = jar_of(cookie('myacinfo', 'apple.com'), cookie('ADCDownloadAuth', 'apple.com', expires: Time.now - 60))
    e = assert_raises(AppleCookie::MissingCookies) { AppleCookie.download_cookie_header(jar, DOWNLOAD) }
    assert_includes e.message, 'ADCDownloadAuth'
    refute_includes e.message, SECRET
  end

  def test_missing_required_cookies_are_named_not_valued
    e = assert_raises(AppleCookie::MissingCookies) { AppleCookie.download_cookie_header(jar_of(*SESSION_COOKIES), DOWNLOAD) }
    assert_includes e.message, 'ADCDownloadAuth'
    refute_includes e.message, 'myacinfo' # present
    refute_includes e.message, SECRET
  end

  def test_a_cookie_for_another_domain_is_not_sent
    jar = jar_of(cookie('myacinfo', 'example.com'), cookie('ADCDownloadAuth', 'apple.com'))
    assert_raises(AppleCookie::MissingCookies) { AppleCookie.download_cookie_header(jar, DOWNLOAD) }
  end
end

class MintTest < Minitest::Test
  def jar
    AppleCookie.load_jar(AppleCookie.parse_session(session_string(SESSION_COOKIES)))
  end

  def test_the_post_carries_the_session_cookies_and_the_response_cookies_join_the_jar
    seen = nil
    poster = lambda do |uri, cookie_header|
      seen = [uri.to_s, cookie_header]
      Response.new('200', ["ADCDownloadAuth=#{SECRET}-a; Domain=apple.com; Path=/", "DSESSIONID=#{SECRET}-d; Path=/"])
    end
    j = jar
    assert_equal '200', AppleCookie.mint(j, poster: poster).status
    assert_equal AppleCookie::LIST_DOWNLOADS, seen[0]
    assert_includes seen[1], "myacinfo=#{SECRET}-myacinfo"
    names = AppleCookie.download_cookie_header(j, URI('https://download.developer.apple.com/x.xip')).split('; ').map { |p| p.split('=')[0] }
    assert_includes names, 'ADCDownloadAuth'
  end

  def test_a_non_200_returns_the_status_and_ignores_its_cookies
    j = jar
    poster = ->(_u, _c) { Response.new('403', ["ADCDownloadAuth=#{SECRET}; Domain=apple.com; Path=/"]) }
    assert_equal '403', AppleCookie.mint(j, poster: poster).status
    assert_raises(AppleCookie::MissingCookies) { AppleCookie.download_cookie_header(j, URI('https://download.developer.apple.com/x')) }
  end
end

class ExpiredBodyTest < Minitest::Test
  def jar = AppleCookie.load_jar(AppleCookie.parse_session(session_string(SESSION_COOKIES)))

  def test_a_200_with_a_non_zero_result_code_is_expired_and_ignores_its_cookies
    j = jar
    poster = ->(_u, _c) { Response.new('200', ["ADCDownloadAuth=#{SECRET}; Domain=apple.com; Path=/"], 1100, 'Your session has expired.') }
    out = AppleCookie.mint(j, poster: poster)
    assert out.expired?
    assert_equal 1100, out.result_code
    assert_raises(AppleCookie::MissingCookies) { AppleCookie.download_cookie_header(j, URI('https://download.developer.apple.com/x')) }
  end

  def test_a_200_with_result_code_zero_or_no_body_is_not_expired
    refute AppleCookie.mint(jar, poster: ->(_u, _c) { Response.new('200', [], 0, nil) }).expired?
    refute AppleCookie.mint(jar, poster: ->(_u, _c) { Response.new('200', []) }).expired?
  end

  def test_parse_result_reads_json_defensively
    assert_equal [1100, 'Your session has expired.'], AppleCookie.parse_result('{"resultCode":1100,"resultString":"Your session has expired."}')
    assert_equal [0, nil], AppleCookie.parse_result('{"resultCode":0}')
    assert_equal [nil, nil], AppleCookie.parse_result('<html>not json</html>')
    assert_equal [nil, nil], AppleCookie.parse_result('[1,2]')
    assert_equal [nil, nil], AppleCookie.parse_result('{"resultCode":"x"}')
    assert_equal [nil, nil], AppleCookie.parse_result('{"resultCode":"11.5"}')
    assert_equal [1100, nil], AppleCookie.parse_result('{"resultCode":"1100"}')
    assert_equal [0, nil], AppleCookie.parse_result('{"resultCode":"0"}')
    assert_equal [nil, nil], AppleCookie.parse_result(nil)
    assert_operator AppleCookie.parse_result(%({"resultCode":1,"resultString":"#{'a' * 500}"}))[1].length, :<=, 80
  end
end

class RunTest < Minitest::Test
  OK = Response.new('200', ["ADCDownloadAuth=#{SECRET}-a; Domain=apple.com; Path=/", "DSESSIONID=#{SECRET}-d; Path=/"])
  DENIED = Response.new('403', [])
  EXPIRED = Response.new('200', ["ADCDownloadAuth=#{SECRET}-a; Domain=apple.com; Path=/"], 1100, 'Your session has expired. Please log in.')

  def setup
    @execs = []
    @refreshes = 0
    @execer = ->(env, argv) { @execs << [env, argv] }
    @refresher = -> { @refreshes += 1 }
    @env = { 'FASTLANE_SESSION' => session_string(SESSION_COOKIES), 'WITH_APPLE_COOKIE_INNER' => '1',
             'PATH' => '/usr/bin', 'WITH_APPLE_COOKIE_SELF' => '/x/with-apple-cookie' }
  end

  def run_flow(responses, env: @env, argv: %w[python3 build.py --xip URL])
    queue = responses.dup
    AppleCookie.run(env: env, argv: argv, poster: ->(_u, _c) { queue.shift }, refresher: @refresher, execer: @execer)
  end

  def test_success_execs_the_command_with_the_cookie_in_env_only
    run_flow([OK])
    env, argv = @execs.fetch(0)
    assert_equal %w[python3 build.py --xip URL], argv
    assert_includes env['APPLE_DOWNLOAD_COOKIE'], "ADCDownloadAuth=#{SECRET}-a"
    refute argv.any? { |a| a.include?(SECRET) }, 'the cookie must never be in argv'
    assert_nil env['FASTLANE_SESSION'], 'the child does not need the session'
    assert_nil env['FASTLANE_USER']
    assert_nil env['SMS_NUMBER']
    assert_equal 0, @refreshes
  end

  def test_a_rejected_session_refreshes_once_and_re_executes_the_wrapper_with_a_fresh_op_run
    run_flow([DENIED])
    assert_equal 1, @refreshes
    env, argv = @execs.fetch(0)
    assert_equal '1', env['WITH_APPLE_COOKIE_REFRESHED']
    assert_nil env['WITH_APPLE_COOKIE_INNER'], 'so op run resolves the refreshed session again'
    assert_nil env['FASTLANE_SESSION']
    assert_nil env['APPLE_DOWNLOAD_COOKIE']
    assert_equal ['/x/with-apple-cookie', 'python3', 'build.py', '--xip', 'URL'], argv
  end

  def test_a_second_rejection_after_the_refresh_fails_without_refreshing_again
    env = @env.merge('WITH_APPLE_COOKIE_REFRESHED' => '1')
    e = assert_raises(AppleCookie::MintFailed) { run_flow([DENIED], env: env) }
    assert_includes e.message, '403'
    assert_equal 0, @refreshes
    assert_empty @execs
  end

  def test_a_200_with_an_expired_result_code_refreshes_once_and_re_executes
    logs = []
    queue = [EXPIRED]
    AppleCookie.run(env: @env, argv: %w[x], poster: ->(_u, _c) { queue.shift }, refresher: @refresher, execer: @execer,
                    log: ->(m) { logs << m })
    assert_equal 1, @refreshes
    assert_equal '1', @execs.fetch(0)[0]['WITH_APPLE_COOKIE_REFRESHED']
    assert_nil @execs[0][0]['APPLE_DOWNLOAD_COOKIE']
    assert_match(/HTTP 200.*resultCode 1100/, logs.fetch(0))
    refute_includes logs.join, SECRET
  end

  def test_a_second_expired_result_after_the_refresh_fails_mentioning_result_code
    env = @env.merge('WITH_APPLE_COOKIE_REFRESHED' => '1')
    e = assert_raises(AppleCookie::MintFailed) { run_flow([EXPIRED], env: env) }
    assert_includes e.message, 'resultCode 1100'
    refute_includes e.message, SECRET
    assert_equal 0, @refreshes
    assert_empty @execs
  end

  def test_a_200_with_result_code_zero_and_no_cookie_is_missing_cookies
    assert_raises(AppleCookie::MissingCookies) { run_flow([Response.new('200', [], 0, nil)]) }
    assert_empty @execs
  end

  def test_a_string_result_code_1100_is_expired_and_refreshes
    code, str = AppleCookie.parse_result('{"resultCode":"1100","resultString":"Your session has expired."}')
    run_flow([Response.new('200', [], code, str)])
    assert_equal 1, @refreshes
  end

  def test_a_string_result_code_0_is_not_expired
    code, = AppleCookie.parse_result('{"resultCode":"0"}')
    assert_raises(AppleCookie::MissingCookies) { run_flow([Response.new('200', [], code, nil)]) }
    assert_equal 0, @refreshes
  end

  def test_a_failed_refresh_fails_and_execs_nothing
    @refresher = -> { raise AppleCookie::MintFailed, 'refresh_session failed' }
    assert_raises(AppleCookie::MintFailed) { run_flow([DENIED]) }
    assert_empty @execs
  end

  def test_a_missing_session_is_a_clear_error
    e = assert_raises(AppleCookie::SessionError) { run_flow([OK], env: { 'PATH' => '/usr/bin' }) }
    assert_includes e.message, 'FASTLANE_SESSION'
  end

  def test_errors_never_contain_cookie_values
    env = @env.merge('WITH_APPLE_COOKIE_REFRESHED' => '1')
    e = assert_raises(AppleCookie::MintFailed) { run_flow([DENIED], env: env) }
    refute_includes e.message, SECRET
    e = assert_raises(AppleCookie::MissingCookies) { run_flow([Response.new('200', [])]) }
    refute_includes e.message, SECRET
  end
end

class RefreshSessionTest < Minitest::Test
  def run_refresh(ok: true)
    calls = []
    runner = lambda do |env, *argv, **opts|
      calls << { env: env, argv: argv, opts: opts, bundler_env: ENV.fetch('RUBYOPT', nil) }
      ok
    end
    AppleCookie.stub(:verified_fastlane_path, '/pinned/fastlane') { AppleCookie.refresh_session(runner: runner) }
    calls.first
  end

  def test_child_does_not_inherit_the_bundled_env
    require 'bundler'
    seen = nil
    runner = ->(_env, *_argv, **_opts) { seen = ENV.fetch('RUBYOPT', ''); true }
    AppleCookie.stub(:verified_fastlane_path, '/pinned/fastlane') { AppleCookie.refresh_session(runner: runner) }
    refute_includes seen, 'bundler/setup'
  end

  def test_child_gets_gemfile_and_utf8_locale
    call = run_refresh
    assert_equal '/pinned/fastlane/Gemfile', call[:env]['BUNDLE_GEMFILE']
    assert_equal 'en_US.UTF-8', call[:env]['LANG']
    assert_equal 'en_US.UTF-8', call[:env]['LC_ALL']
    assert_equal %w[bundle exec fastlane ios refresh_session], call[:argv]
  end

  def test_a_failing_lane_raises
    assert_raises(AppleCookie::MintFailed) { run_refresh(ok: false) }
  end
end
