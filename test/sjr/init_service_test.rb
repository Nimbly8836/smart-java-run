# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"

class SJRInitServiceTest < Minitest::Test
  def test_basic_dry_run_returns_generated_config_without_writing
    Dir.mktmpdir do |dir|
      result = SJR::Services::InitService.new(project_root: dir, mode: "basic", dry_run: true).call

      assert_equal true, result[:ok]
      assert_equal "init", result[:action]
      assert_includes result[:data][:generated_config], "[app]"
      refute File.exist?(File.join(dir, "sjr.toml"))
    end
  end

  def test_smart_dry_run_infers_project_type_and_watch_paths
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "pom.xml"), "<project />")
      FileUtils.mkdir_p(File.join(dir, "zxkj-server/src/main/java"))
      FileUtils.mkdir_p(File.join(dir, "zxkj-server/src/main/resources"))

      result = SJR::Services::InitService.new(project_root: dir, mode: "smart", dry_run: true).call

      assert_equal true, result[:ok]
      assert_equal :maven, result[:data][:project_type]
      assert_equal ["zxkj-server/src/main/java", "zxkj-server/src/main/resources"], result[:data][:watch][:paths]
      assert_includes result[:data][:generated_config], 'paths = ["zxkj-server/src/main/java", "zxkj-server/src/main/resources"]'
      refute File.exist?(File.join(dir, "sjr.toml"))
    end
  end

  def test_existing_config_requires_overwrite
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "sjr.toml"), "[app]\nname = \"existing\"\n")

      result = SJR::Services::InitService.new(project_root: dir, mode: "basic").call

      assert_equal false, result[:ok]
      assert_equal "CONFIG_EXISTS", result[:error][:code]
    end
  end

  def test_overwrite_requires_confirm
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "sjr.toml"), "[app]\nname = \"existing\"\n")

      result = SJR::Services::InitService.new(project_root: dir, mode: "basic", overwrite: true).call

      assert_equal false, result[:ok]
      assert_equal "CONFIRM_REQUIRED", result[:error][:code]
    end
  end

  def test_confirmed_overwrite_writes_generated_config
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "pom.xml"), "<project />")
      File.write(File.join(dir, "sjr.toml"), "[app]\nname = \"existing\"\n")

      result = SJR::Services::InitService.new(project_root: dir, mode: "smart", overwrite: true, confirm: true).call

      assert_equal true, result[:ok]
      assert File.exist?(File.join(dir, "sjr.toml"))
      assert_includes File.read(File.join(dir, "sjr.toml")), "debounce = 10.0"
    end
  end
end
