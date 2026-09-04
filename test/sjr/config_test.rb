# frozen_string_literal: true

require 'test_helper'
require 'tmpdir'

class SJRConfigTest < Minitest::Test
  def test_missing_config_uses_defaults
    config = SJR::Config.load(nil)

    assert_equal 'app', config.app_name
    assert_nil config.jar
    assert_equal 'auto', config.build
    assert_equal true, config.skip_tests
    assert_nil config.daemon
    assert_nil config.profiles
    assert_empty config.java_opts
    assert_empty config.app_args
    refute config.jrebel_enabled
    assert_nil config.jrebel_agent_path
    assert_equal '.sjr/app.pid', config.pid_file
    assert_equal '.sjr/app.log', config.log_file
  end

  def test_populated_config_parses_sections_and_shell_splits_options
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'sjr.toml')
      File.write(path, <<~TOML)
        [app]
        name = "orders"
        jar = "target/orders.jar"
        build = "never"
        skip_tests = false

        [run]
        daemon = true
        profiles = "dev,local"
        java_opts = "-Xms512m -Dapp.name='Orders API'"
        app_args = "--server.port=8081 --message='hello world'"

        [env]
        SPRING_PROFILES_ACTIVE = "dev"
        APP_ENV = "local"

        [jrebel]
        enabled = true
        agent_path = "/opt/jrebel/jrebel.jar"

        [paths]
        pid_file = "tmp/orders.pid"
        log_file = "tmp/orders.log"
      TOML

      config = SJR::Config.load(path)

      assert_equal 'orders', config.app_name
      assert_equal 'target/orders.jar', config.jar
      assert_equal 'never', config.build
      assert_equal false, config.skip_tests
      assert_equal true, config.daemon
      assert_equal 'dev,local', config.profiles
      assert_equal ['-Xms512m', '-Dapp.name=Orders API'], config.java_opts
      assert_equal ['--server.port=8081', '--message=hello world'], config.app_args
      assert_equal({ 'SPRING_PROFILES_ACTIVE' => 'dev', 'APP_ENV' => 'local' }, config.env)
      assert_equal true, config.jrebel_enabled
      assert_equal '/opt/jrebel/jrebel.jar', config.jrebel_agent_path
      assert_equal 'tmp/orders.pid', config.pid_file
      assert_equal 'tmp/orders.log', config.log_file
    end
  end

  def test_top_level_jrebel_boolean_is_a_shortcut
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'sjr.toml')
      File.write(path, "jrebel = true\n")

      config = SJR::Config.load(path)

      assert_equal true, config.jrebel_enabled
      assert_nil config.jrebel_agent_path
    end
  end

  def test_empty_optional_string_fields_become_nil
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'sjr.toml')
      File.write(path, <<~TOML)
        [app]
        jar = ""

        [run]
        profiles = ""

        [jrebel]
        agent_path = ""
      TOML

      config = SJR::Config.load(path)

      assert_nil config.jar
      assert_nil config.profiles
      assert_nil config.jrebel_agent_path
    end
  end

  def test_default_watch_config
    config = SJR::Config.load(nil)

    refute config.watch_enabled
    assert_nil config.watch_command
    refute config.watch_paths_configured?
    assert_equal ['src/main/java', 'src/main/resources'], config.watch_paths
    assert_equal 1.0, config.watch_interval
    assert_equal 1.0, config.watch_debounce
    assert_equal '.sjr/watch.pid', config.watch_pid_file
    assert_equal '.sjr/watch.log', config.watch_log_file
  end

  def test_parses_watch_config
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'sjr.toml')
      File.write(path, <<~TOML)
        [watch]
        enabled = true
        command = "mvn compile"
        paths = ["src/main/java", "config"]
        interval = 0.5
        debounce = 3.5
        pid_file = ".sjr/custom-watch.pid"
        log_file = ".sjr/custom-watch.log"
      TOML

      config = SJR::Config.load(path)

      assert_equal true, config.watch_enabled
      assert_equal 'mvn compile', config.watch_command
      assert_equal true, config.watch_paths_configured?
      assert_equal ['src/main/java', 'config'], config.watch_paths
      assert_equal 0.5, config.watch_interval
      assert_equal 3.5, config.watch_debounce
      assert_equal '.sjr/custom-watch.pid', config.watch_pid_file
      assert_equal '.sjr/custom-watch.log', config.watch_log_file
    end
  end
end
