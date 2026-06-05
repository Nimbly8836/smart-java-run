# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"

class SJRDetectorsTest < Minitest::Test
  def test_explicit_jar_wins_over_configured_and_detected_jars
    Dir.mktmpdir do |dir|
      explicit = write_jar(dir, "custom/run.jar")
      configured = write_jar(dir, "configured/app.jar")
      write_jar(dir, "target/app.jar")

      jar = SJR::Detectors.find_jar(root: dir, explicit_jar: "custom/run.jar", config_jar: configured)

      assert_equal explicit, jar
    end
  end

  def test_configured_jar_wins_over_detected_jars
    Dir.mktmpdir do |dir|
      configured = write_jar(dir, "configured/app.jar")
      write_jar(dir, "target/app.jar")

      jar = SJR::Detectors.find_jar(root: dir, explicit_jar: nil, config_jar: "configured/app.jar")

      assert_equal configured, jar
    end
  end

  def test_target_jar_wins_over_gradle_libs_jar
    Dir.mktmpdir do |dir|
      target = write_jar(dir, "target/app.jar")
      write_jar(dir, "build/libs/app.jar")

      jar = SJR::Detectors.find_jar(root: dir, explicit_jar: nil, config_jar: nil)

      assert_equal target, jar
    end
  end

  def test_build_libs_jar_is_used_when_target_has_no_runnable_jar
    Dir.mktmpdir do |dir|
      gradle = write_jar(dir, "build/libs/app.jar")

      jar = SJR::Detectors.find_jar(root: dir, explicit_jar: nil, config_jar: nil)

      assert_equal gradle, jar
    end
  end

  def test_nested_spring_boot_jar_is_used_for_multi_module_projects
    Dir.mktmpdir do |dir|
      write_jar(dir, "zxkj-module-sds/target/zxkj-module-sds.jar")
      boot = write_jar(dir, "zxkj-server/target/zxkj-server.jar")
      write_jar(dir, "zxkj-server/target/zxkj-server.jar.original")

      jar = SJR::Detectors.find_jar(root: dir, explicit_jar: nil, config_jar: nil)

      assert_equal boot, jar
    end
  end

  def test_ignores_sources_javadoc_plain_and_original_jars
    Dir.mktmpdir do |dir|
      write_jar(dir, "target/app-sources.jar")
      write_jar(dir, "target/app-javadoc.jar")
      write_jar(dir, "target/app-plain.jar")
      write_jar(dir, "target/original-app.jar")
      runnable = write_jar(dir, "target/app.jar")

      jar = SJR::Detectors.find_jar(root: dir, explicit_jar: nil, config_jar: nil)

      assert_equal runnable, jar
    end
  end

  def test_returns_nil_when_no_jar_is_found
    Dir.mktmpdir do |dir|
      assert_nil SJR::Detectors.find_jar(root: dir, explicit_jar: nil, config_jar: nil)
    end
  end

  def test_build_command_prefers_maven_wrapper
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "mvnw"), "#!/bin/sh\n")
      File.write(File.join(dir, "pom.xml"), "<project />\n")
      File.write(File.join(dir, "gradlew"), "#!/bin/sh\n")

      assert_equal ["./mvnw", "package", "-DskipTests"], SJR::Detectors.build_command(root: dir)
    end
  end

  def test_build_command_uses_maven_when_pom_exists_without_wrapper
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "pom.xml"), "<project />\n")
      File.write(File.join(dir, "gradlew"), "#!/bin/sh\n")

      assert_equal ["mvn", "package", "-DskipTests"], SJR::Detectors.build_command(root: dir)
    end
  end

  def test_build_command_can_run_maven_tests_when_skip_tests_is_false
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "pom.xml"), "<project />\n")

      assert_equal ["mvn", "package"], SJR::Detectors.build_command(root: dir, skip_tests: false)
    end
  end

  def test_build_command_uses_gradle_wrapper_before_gradle
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "gradlew"), "#!/bin/sh\n")
      File.write(File.join(dir, "build.gradle"), "plugins {}\n")

      assert_equal ["./gradlew", "bootJar", "-x", "test"], SJR::Detectors.build_command(root: dir)
    end
  end

  def test_build_command_uses_gradle_for_gradle_build_file
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "build.gradle.kts"), "plugins {}\n")

      assert_equal ["gradle", "bootJar", "-x", "test"], SJR::Detectors.build_command(root: dir)
    end
  end

  def test_build_command_can_run_gradle_tests_when_skip_tests_is_false
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "build.gradle.kts"), "plugins {}\n")

      assert_equal ["gradle", "bootJar"], SJR::Detectors.build_command(root: dir, skip_tests: false)
    end
  end

  def test_build_command_returns_nil_without_supported_build_files
    Dir.mktmpdir do |dir|
      assert_nil SJR::Detectors.build_command(root: dir)
    end
  end

  def test_watch_command_uses_maven_wrapper
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "mvnw"), "#!/bin/sh\n")

      assert_equal ["./mvnw", "compile", "-DskipTests"], SJR::Detectors.watch_command(root: dir)
    end
  end

  def test_watch_command_uses_maven_without_skip_tests
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "pom.xml"), "<project />")

      assert_equal ["mvn", "compile"], SJR::Detectors.watch_command(root: dir, skip_tests: false)
    end
  end

  def test_watch_command_uses_gradle_wrapper
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "gradlew"), "#!/bin/sh\n")

      assert_equal ["./gradlew", "classes", "-x", "test"], SJR::Detectors.watch_command(root: dir)
    end
  end

  def test_watch_command_uses_gradle_build_file
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "build.gradle.kts"), "plugins {}\n")

      assert_equal ["gradle", "classes", "-x", "test"], SJR::Detectors.watch_command(root: dir)
    end
  end

  private

  def write_jar(root, relative_path)
    path = File.join(root, relative_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "jar\n")
    File.expand_path(path)
  end
end
