# frozen_string_literal: true

# The dedicated blackpaw-fastlane clone that refresh_session and the cookie mint run from: pinned to a commit,
# kept outside the live agent workspaces, and verified (HEAD at the pin, no edits to tracked files) before any
# of its code runs. Plain stdlib Ruby: it must work before `bundle exec` loads the clone's Gemfile.
#
#   ruby fastlane_checkout.rb ensure   clone or fetch to the pinned commit (what the job runs first)
#   ruby fastlane_checkout.rb verify   print the checkout path if it is the pinned commit, else fail
#
# Environment: BLACKPAW_FASTLANE_PATH (default ~/.cache/appwright-sdk-index/blackpaw-fastlane), BLACKPAW_FASTLANE_REF
# (a full commit SHA; default blackpaw-fastlane.ref next to this file, v0.2.0), BLACKPAW_FASTLANE_REPO (clone URL).
require 'open3'
require 'fileutils'

module FastlaneCheckout
  PIN_FILE = File.join(__dir__, 'blackpaw-fastlane.ref')
  DEFAULT_REPO = 'https://github.com/blackpaw-studio/blackpaw-fastlane.git'
  AGENT_WORKSPACES = '/.leo/agents/'

  class Error < StandardError; end

  Settings = Data.define(:path, :ref, :repo)

  def self.settings(env)
    home = env.fetch('HOME') { Dir.home }
    path = File.expand_path(env.fetch('BLACKPAW_FASTLANE_PATH', File.join(home, '.cache/appwright-sdk-index/blackpaw-fastlane')))
    ref = env.fetch('BLACKPAW_FASTLANE_REF') { File.read(PIN_FILE).strip }
    raise Error, 'BLACKPAW_FASTLANE_REF must be a full 40-character commit SHA (tags and branches move)' unless ref.match?(/\A\h{40}\z/)

    real = File.exist?(path) ? File.realpath(path) : path
    if [path, real].any? { |p| "#{p}/".include?(AGENT_WORKSPACES) }
      raise Error, "#{path} is inside a live agent workspace; use a dedicated clone (run fastlane_checkout.rb ensure)"
    end

    Settings.new(path: path, ref: ref, repo: env.fetch('BLACKPAW_FASTLANE_REPO', DEFAULT_REPO))
  end

  def self.run_git(*args)
    out, status = Open3.capture2e('git', *args)
    [out.strip, status.success?]
  end

  # Clone (or fetch) into the dedicated path and check out the pinned commit, discarding local edits there.
  def self.ensure!(settings, git: method(:run_git))
    path = settings.path
    unless File.directory?(File.join(path, '.git'))
      FileUtils.mkdir_p(File.dirname(path))
      out, ok = git.call('clone', '--quiet', settings.repo, path)
      raise Error, "git clone failed: #{out[-300..]}" unless ok
    end
    out, ok = git.call('-C', path, 'fetch', '--quiet', 'origin')
    raise Error, "git fetch failed: #{out[-300..]}" unless ok
    out, ok = git.call('-C', path, 'checkout', '--quiet', '--detach', '--force', settings.ref)
    raise Error, "git checkout #{settings.ref} failed: #{out[-300..]}" unless ok

    verify!(settings, git: git)
  end

  # The checkout path, once it is proven to be the pinned commit with unmodified tracked files.
  def self.verify!(settings, git: method(:run_git))
    path = settings.path
    top, ok = git.call('-C', path, 'rev-parse', '--show-toplevel')
    unless ok && File.realpath(top) == File.realpath(path)
      raise Error, "#{path} is not a blackpaw-fastlane checkout (run: ruby fastlane_checkout.rb ensure)"
    end

    head, = git.call('-C', path, 'rev-parse', 'HEAD')
    raise Error, "#{path} is not at the pinned commit #{settings.ref} (HEAD is #{head[0, 12]}); run: ruby fastlane_checkout.rb ensure" unless head == settings.ref

    dirty, ok = git.call('-C', path, 'status', '--porcelain', '--untracked-files=no')
    raise Error, "#{path} has modified tracked files" unless ok && dirty.empty?

    path
  end

  def self.main(argv: ARGV, env: ENV)
    settings = settings(env.to_h)
    case argv.first
    when 'ensure' then puts ensure!(settings)
    when 'verify' then puts verify!(settings)
    else
      warn 'usage: fastlane_checkout.rb ensure|verify'
      exit 2
    end
  rescue Error => e
    warn "fastlane_checkout: #{e.message}"
    exit 1
  end
end

FastlaneCheckout.main if $PROGRAM_NAME == __FILE__
