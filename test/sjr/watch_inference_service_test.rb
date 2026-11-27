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
      FileUtils.mkdir_p(File.join(dir, "copies/.worktrees/old/src/main/java"))
      FileUtils.mkdir_p(File.join(dir, "zxkj-server/target/generated/src/main/java"))

      result = SJR::Services::WatchInferenceService.new(project_root: dir).call

      assert_equal true, result[:ok]
      assert_equal ["zxkj-server/src/main/java", "zxkj-server/src/main/resources"], result[:data][:paths]
      assert_equal true, result[:data][:inferred]
      assert_equal :maven, result[:data][:project_type]
    end
  end

  def test_walks_only_top_level_maven_modules_recursively
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "pom.xml"), <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <project xmlns="http://maven.apache.org/POM/4.0.0">
          <modelVersion>4.0.0</modelVersion>
          <modules>
            <module> services </module>
            <!-- <module>commented</module> -->
            <module>copies/.worktrees/old</module>
            <module>target/generated</module>
            <module>build/generated</module>
            <module>.sjr/generated</module>
            <module>${module.name}</module>
          </modules>
          <profiles><profile><modules><module>profile</module></modules></profile></profiles>
        </project>
      XML
      FileUtils.mkdir_p(File.join(dir, "services"))
      File.write(File.join(dir, "services/pom.xml"), <<~XML)
        <m:project xmlns:m="http://maven.apache.org/POM/4.0.0">
          <!-- <m:modules><m:module>inactive</m:module></m:modules> -->
          <m:modules><m:module>api&amp;web</m:module></m:modules>
        </m:project>
      XML
      write_module(dir, "services/api&web", "java", "resources")
      write_module(dir, "services/inactive", "java")
      %w[commented profile unrelated copies/.worktrees/old target/generated build/generated .sjr/generated ${module.name}].each do |name|
        write_module(dir, name, "java")
      end
      FileUtils.mkdir_p(File.join(dir, "src/main/resources"))

      result = SJR::Services::WatchInferenceService.new(project_root: dir).call

      assert_equal true, result[:ok]
      assert_equal ["services/api&web/src/main/java", "services/api&web/src/main/resources", "src/main/resources"],
                   result[:data][:paths]
    end
  end

  def test_maven_pom_with_only_commented_modules_does_not_glob_for_sources
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "pom.xml"), "<project><!-- <modules><module>disabled</module></modules> --></project>")
      write_module(dir, "disabled", "java")

      result = SJR::Services::WatchInferenceService.new(project_root: dir).call

      assert_empty result[:data][:paths]
    end
  end

  def test_skips_maven_module_cycles_symlinks_and_paths_outside_the_project
    Dir.mktmpdir do |workspace|
      dir = File.join(workspace, "app")
      write_module(workspace, "app-copy", "resources")
      write_module(dir, "api", "java")
      write_module(dir, "unrelated", "java")
      File.write(File.join(dir, "pom.xml"), <<~XML)
        <project><modules>
          <module>api</module>
          <module>./api</module>
          <module>../app-copy</module>
          <module>external-link</module>
          <module>internal-link</module>
          <module>loop</module>
          <module>linked-pom</module>
        </modules></project>
      XML
      File.write(File.join(dir, "api/pom.xml"), "<project><modules><module>..</module></modules></project>")
      File.symlink(File.join(workspace, "app-copy"), File.join(dir, "external-link"))
      File.symlink(File.join(dir, "unrelated"), File.join(dir, "internal-link"))
      File.symlink(dir, File.join(dir, "loop"))
      File.symlink(File.join(workspace, "app-copy/src/main/resources"), File.join(dir, "api/src/main/resources"))
      FileUtils.mkdir_p(File.join(dir, "linked-pom/src/main/java"))
      File.symlink(File.join(workspace, "app-copy/pom.xml"), File.join(dir, "linked-pom/pom.xml"))

      result = SJR::Services::WatchInferenceService.new(project_root: dir).call

      assert_equal ["api/src/main/java"], result[:data][:paths]
    end
  end

  def test_gradle_keeps_recursive_source_discovery
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "build.gradle.kts"), "")
      FileUtils.mkdir_p(File.join(dir, "app/src/main/java"))
      FileUtils.mkdir_p(File.join(dir, "app/.worktrees/copy/src/main/resources"))

      result = SJR::Services::WatchInferenceService.new(project_root: dir).call

      assert_equal :gradle, result[:data][:project_type]
      assert_equal ["app/src/main/java"], result[:data][:paths]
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

  private

  def write_module(root, name, *source_dirs)
    dir = File.join(root, name)
    source_dirs.each { |source| FileUtils.mkdir_p(File.join(dir, "src/main", source)) }
    File.write(File.join(dir, "pom.xml"), "<project />")
  end
end
