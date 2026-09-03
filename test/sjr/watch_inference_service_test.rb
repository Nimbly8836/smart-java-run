# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"

class SJRWatchInferenceServiceTest < Minitest::Test
  def test_infers_nested_source_paths_and_excludes_build_outputs
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "pom.xml"), "<project />")
      FileUtils.mkdir_p(File.join(dir, "zxkj-server/src/main/java"))
      FileUtils.mkdir_p(File.join(dir, "zxkj-server/src/main/resources"))
      FileUtils.mkdir_p(File.join(dir, "zxkj-server/target/classes"))
      FileUtils.mkdir_p(File.join(dir, "build/generated/src/main/java"))
      FileUtils.mkdir_p(File.join(dir, ".sjr/src/main/resources"))

      result = SJR::Services::WatchInferenceService.new(project_root: dir).call

      assert_equal true, result[:ok]
      assert_equal ["zxkj-server/src/main/java", "zxkj-server/src/main/resources"], result[:data][:paths]
      assert_equal true, result[:data][:inferred]
      assert_equal :maven, result[:data][:project_type]
    end
  end

  def test_falls_back_to_root_defaults_when_no_source_directories_exist
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "pom.xml"), "<project />")

      result = SJR::Services::WatchInferenceService.new(project_root: dir).call

      assert_equal true, result[:ok]
      assert_equal ["src/main/java", "src/main/resources"], result[:data][:paths]
    end
  end
end
