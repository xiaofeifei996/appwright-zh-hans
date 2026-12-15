# frozen_string_literal: true

# Tests for fastlane_checkout.rb against real throwaway git repos (local paths, no network).
#
#   ruby scripts/sdk-index/test_fastlane_checkout.rb
require 'minitest/autorun'
require 'tmpdir'
require 'open3'
require 'fileutils'
require_relative 'fastlane_checkout'

class FastlaneCheckoutTest < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir('fl-checkout')
    @origin = File.join(@tmp, 'origin')
    @path = File.join(@tmp, 'work', 'blackpaw-fastlane')
    FileUtils.mkdir_p(@origin)
    git('init', '-q', '-b', 'main', @origin)
    @first = commit('Gemfile', "source 'https://rubygems.org'\n")
  end

  def teardown = FileUtils.remove_entry(@tmp)

  def git(*args)
    out, st = Open3.capture2e('git', '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', *args)
    raise "git #{args.first} failed: #{out}" unless st.success?

    out.strip
  end

  def commit(file, text)
    File.write(File.join(@origin, file), text)
    git('-C', @origin, 'add', file)
    git('-C', @origin, 'commit', '-q', '-m', "edit #{file}")
    git('-C', @origin, 'rev-parse', 'HEAD')
  end

  def settings(ref: @first, path: @path)
    FastlaneCheckout::Settings.new(path: path, ref: ref, repo: @origin)
  end

  def test_the_shipped_pin_is_a_full_commit_sha
    assert_match(/\A\h{40}\z/, File.read(FastlaneCheckout::PIN_FILE).strip)
  end

  def test_settings_default_to_the_pin_and_a_path_outside_the_agent_workspaces
    s = FastlaneCheckout.settings({ 'HOME' => '/home/runner' })
    assert_equal File.read(FastlaneCheckout::PIN_FILE).strip, s.ref
    refute_includes s.path, '/.leo/agents/'
  end

  def test_settings_take_path_and_ref_from_the_environment
    s = FastlaneCheckout.settings('BLACKPAW_FASTLANE_PATH' => '/runner/work/fl', 'BLACKPAW_FASTLANE_REF' => 'a' * 40)
    assert_equal ['/runner/work/fl', 'a' * 40], [s.path, s.ref]
  end

  def test_a_tag_or_branch_is_not_a_pin
    %w[v0.2.0 main abc123 HEAD].each do |ref|
      assert_raises(FastlaneCheckout::Error, ref) { FastlaneCheckout.settings('BLACKPAW_FASTLANE_REF' => ref) }
    end
  end

  def test_the_live_agent_workspace_is_refused
    path = File.join(Dir.home, '.leo', 'agents', 'blackpaw-fastlane')
    assert_raises(FastlaneCheckout::Error) { FastlaneCheckout.settings('BLACKPAW_FASTLANE_PATH' => path) }
    assert_raises(FastlaneCheckout::Error) { FastlaneCheckout.settings('BLACKPAW_FASTLANE_PATH' => '/x/.leo/agents/y/../y') }
  end

  def test_ensure_clones_and_checks_out_the_pinned_commit
    commit('Gemfile', "# newer\n")
    FastlaneCheckout.ensure!(settings)
    assert_equal @first, git('-C', @path, 'rev-parse', 'HEAD')
    assert_equal @path, FastlaneCheckout.verify!(settings)
  end

  def test_ensure_fetches_a_ref_that_is_newer_than_the_clone
    FastlaneCheckout.ensure!(settings)
    newer = commit('Gemfile', "# newer\n")
    FastlaneCheckout.ensure!(settings(ref: newer))
    assert_equal newer, git('-C', @path, 'rev-parse', 'HEAD')
  end

  def test_ensure_discards_local_edits_in_the_dedicated_clone
    FastlaneCheckout.ensure!(settings)
    File.write(File.join(@path, 'Gemfile'), "evil\n")
    FastlaneCheckout.ensure!(settings)
    assert_equal "source 'https://rubygems.org'", File.read(File.join(@path, 'Gemfile')).strip
  end

  def test_verify_rejects_a_missing_checkout_and_says_how_to_make_one
    e = assert_raises(FastlaneCheckout::Error) { FastlaneCheckout.verify!(settings) }
    assert_match(/ensure/, e.message)
  end

  def test_verify_rejects_a_checkout_at_another_commit
    FastlaneCheckout.ensure!(settings)
    newer = commit('Gemfile', "# newer\n")
    e = assert_raises(FastlaneCheckout::Error) { FastlaneCheckout.verify!(settings(ref: newer)) }
    assert_match(/not at/, e.message)
  end

  def test_verify_rejects_a_modified_tracked_file
    FastlaneCheckout.ensure!(settings)
    File.write(File.join(@path, 'Gemfile'), "gem 'evil'\n")
    assert_raises(FastlaneCheckout::Error) { FastlaneCheckout.verify!(settings) }
  end

  def test_verify_rejects_a_plain_directory_inside_another_checkout
    FileUtils.mkdir_p(File.join(@origin, 'sub'))
    assert_raises(FastlaneCheckout::Error) { FastlaneCheckout.verify!(settings(path: File.join(@origin, 'sub'))) }
  end
end
