#!/usr/bin/env ruby
# frozen_string_literal: true

# Phase 0 probe: can the blackpaw-fastlane Apple ID session (FASTLANE_SESSION) fetch the first
# bytes of an Xcode .xip from download.developer.apple.com, non-interactively?
#
#   FASTLANE_SESSION='op://<vault>/Apple/FASTLANE_SESSION' \
#   BUNDLE_GEMFILE=~/.leo/agents/blackpaw-fastlane/Gemfile \
#     op run -- bundle exec ruby scripts/sdk-index/probe_xip_auth.rb [--inspect] [URL ...]
#
# --portal-login: instead of the stored (App Store Connect) session, log in to the Developer
# Portal with the library's Twilio SMS reader (one SMS login) and use that session in memory
# only; nothing is written to 1Password or disk. Run from the library's bundle, no `op run` needed:
#   BUNDLE_GEMFILE=~/.leo/agents/blackpaw-fastlane/Gemfile bundle exec ruby probe_xip_auth.rb --portal-login
#
# The session never leaves memory and no cookie value is printed: only names, domains and HTTP
# status. Apple requests: 1 listDownloads POST + 1 ranged GET per URL (+1 public xcodereleases fetch).
require 'yaml'
require 'json'
require 'net/http'
require 'uri'
require 'http/cookie'

XAR_MAGIC = 'xar!'
MINT_HOST = 'https://developerservices2.apple.com/services/download'
DEFAULT_URL = 'https://download.developer.apple.com/Developer_Tools/Xcode_27.2/Xcode_27.2.xip'
REQUEST_TIMEOUT = 30
USER_AGENT = 'Appwright-sdk-index-probe'

# FASTLANE_SESSION is a single-line YAML dump of HTTP::Cookie objects ("\n" escaped as backslash-n).
def load_session(raw)
  yaml = raw.gsub('\\n', "\n")
  YAML.safe_load(yaml, permitted_classes: [HTTP::Cookie, Time], aliases: true)
end

def cookie_header(cookies, uri)
  cookies.select { |c| c.valid_for_uri?(uri) && !c.expired? }.map { |c| "#{c.name}=#{c.value}" }.join('; ')
end

def get(uri, headers)
  req = Net::HTTP::Get.new(uri)
  headers.each { |k, v| req[k] = v unless v.to_s.empty? }
  Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: REQUEST_TIMEOUT, read_timeout: REQUEST_TIMEOUT) do |http|
    http.request(req)
  end
end

def set_cookie_names(res)
  (res.get_fields('set-cookie') || []).map { |c| c.split('=', 2).first }
end

# Step 1: POST the Developer Downloads list (what xcodes does). The response sets the cookies that
# authorize download.developer.apple.com; they land in the jar next to the session cookies.
LIST_DOWNLOADS = 'https://developer.apple.com/services-account/QH65B2/downloadws/listDownloads.action'
XCODE_RELEASES = 'https://xcodereleases.com/data.json'

def list_downloads(jar)
  uri = URI(LIST_DOWNLOADS)
  req = Net::HTTP::Post.new(uri)
  req['Cookie'] = HTTP::Cookie.cookie_value(jar.cookies(uri))
  req['User-Agent'] = USER_AGENT
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: REQUEST_TIMEOUT, read_timeout: REQUEST_TIMEOUT) do |http|
    http.request(req)
  end
  (res.get_fields('set-cookie') || []).each { |c| jar.parse(c, uri) }
  names = (res.get_fields('set-cookie') || []).map { |c| c.split('=', 2).first }
  puts "listDownloads: HTTP #{res.code}, Set-Cookie names=#{names.inspect}, body=#{res.body.to_s.bytesize}B"
  res.code == '200'
end

# Newest Xcode with release kind +kind+ (:rc or :beta) from xcodereleases.com (public, unauthenticated).
def newest_prerelease_url
  res = get(URI(XCODE_RELEASES), 'User-Agent' => USER_AGENT)
  data = JSON.parse(res.body)
  pre = data.select { |x| x.dig('version', 'release').key?('rc') || x.dig('version', 'release').key?('beta') }
  pick = pre.first # data.json is newest first
  url = pick.dig('links', 'download', 'url')
  puts "newest pre-release: #{pick['name']} #{pick.dig('version', 'number')} #{pick.dig('version', 'release').keys.first}"
  url
end

# Step 2: ranged GET of the first KiB; success is 206 + XAR magic + Content-Range total.
def probe_range(url, jar)
  uri = URI(url)
  res = get(uri, 'Range' => 'bytes=0-1023', 'Cookie' => HTTP::Cookie.cookie_value(jar.cookies(uri)),
                 'User-Agent' => USER_AGENT)
  body = res.body.to_s.b
  total = res['content-range'].to_s[%r{/(\d+)\z}, 1]
  magic = body[0, 4]
  ok = res.code == '206' && magic == XAR_MAGIC
  puts "range #{File.basename(uri.path)}: HTTP #{res.code}, magic=#{magic.inspect}, " \
       "content-range-total=#{total.inspect}, location=#{res['location'].inspect[0, 80]}"
  [ok, total]
end

def portal_login_cookies
  lib = File.expand_path(ENV.fetch('BLACKPAW_FASTLANE_PATH', '~/.leo/agents/blackpaw-fastlane'))
  require File.join(lib, 'fastlane/actions/support/blackpaw/session/live')
  session = Blackpaw::Session
  settings = session::Settings.from_env(ENV)
  store = session::Live.store(settings)
  session::Live.load_spaceship
  session::TwoFactorHook.install!(Spaceship::Client)
  ENV['SPACESHIP_2FA_SMS_DEFAULT_PHONE_NUMBER'] = settings.phone
  yaml = session::SpaceshipHardening.with_private_cookie_dir do
    session::TwoFactorHook.with_scope(source: session::Live.code_source(store, settings)) do
      Spaceship::Portal.login(settings.user, store.read_password)
      Spaceship::Portal.client.store_cookie
    end
  end
  YAML.safe_load(yaml, permitted_classes: [HTTP::Cookie, Time], aliases: true)
end

portal_login = ARGV.delete('--portal-login')
cookies = if portal_login
            portal_login_cookies
          else
            load_session(ENV['FASTLANE_SESSION'] || abort('FASTLANE_SESSION not set (run under op run)'))
          end
puts 'session cookies: ' + cookies.map { |c| "#{c.name}@#{c.domain}(exp #{c.expires&.utc&.iso8601 || 'session'})" }.join(', ')
inspect_only = ARGV.delete('--inspect')
exit 0 if inspect_only

jar = HTTP::CookieJar.new
cookies.each { |c| jar.add(c) }
exit 1 unless list_downloads(jar)
puts 'download cookies: ' + jar.cookies(URI(DEFAULT_URL)).map { |c| "#{c.name}@#{c.domain}(exp #{c.expires&.utc&.iso8601 || 'session'})" }.join(', ')

urls = ARGV.empty? ? [DEFAULT_URL, newest_prerelease_url] : ARGV
results = urls.map do |url|
  ok, total = probe_range(url, jar)
  puts "RESULT #{ok ? 'GO' : 'NO-GO'} total=#{total.inspect} #{url}"
  ok
end
exit(results.all? ? 0 : 1)
