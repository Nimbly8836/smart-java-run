# frozen_string_literal: true

require 'test_helper'
require 'fileutils'
require 'tmpdir'

class SJRProjectTest < Minitest::Test
  def test_finds_configured_project_from_child_directory
    Dir.mktmpdir do |dir|
      child = File.join(dir, 'src', 'main')
      FileUtils.mkdir_p(child)
      File.write(File.join(dir, 'sjr.toml'), "[app]\n")

      project = SJR::Project.find(child)

      assert_equal dir, project.root
      assert_equal File.join(dir, 'sjr.toml'), project.config_path
      assert_equal :configured, project.type
    end
  end

  def test_closest_configured_project_wins_over_build_files
    Dir.mktmpdir do |dir|
      nested = File.join(dir, 'services', 'api')
      child = File.join(nested, 'src')
      FileUtils.mkdir_p(child)
      File.write(File.join(dir, 'pom.xml'), "<project />\n")
      File.write(File.join(nested, 'sjr.toml'), "[app]\n")
      File.write(File.join(nested, 'build.gradle'), "plugins {}\n")

      project = SJR::Project.find(child)

      assert_equal nested, project.root
      assert_equal File.join(nested, 'sjr.toml'), project.config_path
      assert_equal :configured, project.type
    end
  end

  def test_finds_all_configured_projects_below_directory
    Dir.mktmpdir do |dir|
      nested = File.join(dir, 'services', 'api')
      FileUtils.mkdir_p(nested)
      File.write(File.join(dir, 'sjr.toml'), "[app]\n")
      File.write(File.join(nested, 'sjr.toml'), "[app]\n")
      File.write(File.join(dir, 'pom.xml'), "<project />\n")

      projects = SJR::Project.find_all(dir)

      assert_equal [dir, nested], projects.map(&:root)
      assert_equal [File.join(dir, 'sjr.toml'), File.join(nested, 'sjr.toml')], projects.map(&:config_path)
      assert(projects.all? { |project| project.type == :configured })
    end
  end

  def test_detects_maven_project_from_pom_xml
    Dir.mktmpdir do |dir|
      child = File.join(dir, 'src', 'test')
      FileUtils.mkdir_p(child)
      File.write(File.join(dir, 'pom.xml'), "<project />\n")

      project = SJR::Project.find(child)

      assert_equal dir, project.root
      assert_nil project.config_path
      assert_equal :maven, project.type
    end
  end

  def test_detects_maven_project_from_mvnw
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'mvnw'), "#!/bin/sh\n")

      project = SJR::Project.find(dir)

      assert_equal dir, project.root
      assert_nil project.config_path
      assert_equal :maven, project.type
    end
  end

  def test_detects_gradle_project_from_build_gradle
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'build.gradle'), "plugins {}\n")

      project = SJR::Project.find(dir)

      assert_equal dir, project.root
      assert_nil project.config_path
      assert_equal :gradle, project.type
    end
  end

  def test_detects_gradle_project_from_build_gradle_kts
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'build.gradle.kts'), "plugins {}\n")

      project = SJR::Project.find(dir)

      assert_equal dir, project.root
      assert_nil project.config_path
      assert_equal :gradle, project.type
    end
  end

  def test_detects_gradle_project_from_gradlew
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'gradlew'), "#!/bin/sh\n")

      project = SJR::Project.find(dir)

      assert_equal dir, project.root
      assert_nil project.config_path
      assert_equal :gradle, project.type
    end
  end
end
