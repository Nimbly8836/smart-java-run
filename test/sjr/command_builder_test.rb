# frozen_string_literal: true

require "test_helper"

class SJRCommandBuilderTest < Minitest::Test
  def test_builds_java_command_with_jrebel_java_opts_profile_and_app_args
    command = SJR::CommandBuilder.build(
      jar: "/apps/demo.jar",
      java_opts: ["-Xmx512m", "-Dserver.port=8081"],
      app_args: ["--debug"],
      profile: "dev",
      jrebel_agent: "/tools/jrebel.jar"
    )

    assert_equal [
      "java",
      "-javaagent:/tools/jrebel.jar",
      "-Xmx512m",
      "-Dserver.port=8081",
      "-jar",
      "/apps/demo.jar",
      "--spring.profiles.active=dev",
      "--debug"
    ], command
  end

  def test_builds_java_command_with_native_jrebel_agent
    command = SJR::CommandBuilder.build(
      jar: "/apps/demo.jar",
      java_opts: [],
      app_args: [],
      profile: nil,
      jrebel_agent: "/tools/libjrebel64.dylib"
    )

    assert_equal ["java", "-agentpath:/tools/libjrebel64.dylib", "-jar", "/apps/demo.jar"], command
  end

  def test_builds_java_command_with_linux_native_jrebel_agent
    command = SJR::CommandBuilder.build(
      jar: "/apps/demo.jar",
      java_opts: [],
      app_args: [],
      profile: nil,
      jrebel_agent: "/tools/libjrebel64.so"
    )

    assert_equal ["java", "-agentpath:/tools/libjrebel64.so", "-jar", "/apps/demo.jar"], command
  end

  def test_builds_java_command_with_windows_native_jrebel_agent
    command = SJR::CommandBuilder.build(
      jar: "/apps/demo.jar",
      java_opts: [],
      app_args: [],
      profile: nil,
      jrebel_agent: "C:/tools/jrebel64.dll"
    )

    assert_equal ["java", "-agentpath:C:/tools/jrebel64.dll", "-jar", "/apps/demo.jar"], command
  end

  def test_unknown_jrebel_agent_extension_raises_clear_error
    error = assert_raises(SJR::CommandBuilder::UnsupportedJRebelAgent) do
      SJR::CommandBuilder.build(
        jar: "/apps/demo.jar",
        java_opts: [],
        app_args: [],
        profile: nil,
        jrebel_agent: "/tools/jrebel.txt"
      )
    end

    assert_includes error.message, ".jar"
    assert_includes error.message, ".dylib"
    assert_includes error.message, ".so"
    assert_includes error.message, ".dll"
  end

  def test_profile_is_not_added_when_app_args_already_set_spring_profiles
    command = SJR::CommandBuilder.build(
      jar: "/apps/demo.jar",
      java_opts: [],
      app_args: ["--spring.profiles.active=prod"],
      profile: "dev",
      jrebel_agent: nil
    )

    assert_equal ["java", "-jar", "/apps/demo.jar", "--spring.profiles.active=prod"], command
  end

  def test_disabled_jrebel_omits_javaagent_argument
    command = SJR::CommandBuilder.build(
      jar: "/apps/demo.jar",
      java_opts: [],
      app_args: [],
      profile: nil,
      jrebel_agent: nil
    )

    assert_equal ["java", "-jar", "/apps/demo.jar"], command
  end
end
