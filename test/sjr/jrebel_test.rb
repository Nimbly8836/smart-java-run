# frozen_string_literal: true

require 'test_helper'
require 'fileutils'
require 'tmpdir'

class SJRJRebelTest < Minitest::Test
  def test_disabled_returns_nil
    Dir.mktmpdir do |home|
      assert_nil SJR::JRebel.resolve(enabled: false, agent_path: nil, env: {}, home: home)
    end
  end

  def test_configured_agent_path_wins
    Dir.mktmpdir do |dir|
      configured = write_jar(dir, 'configured/jrebel.jar')
      env_jar = write_jar(dir, 'env/jrebel.jar')

      agent = SJR::JRebel.resolve(
        enabled: true,
        agent_path: configured,
        env: { 'JREBEL_JAR' => env_jar },
        home: dir
      )

      assert_equal configured, agent
    end
  end

  def test_jrebel_jar_environment_variable_wins_after_configured_path
    Dir.mktmpdir do |dir|
      env_jar = write_jar(dir, 'env/jrebel.jar')
      home_jar = write_jar(dir, 'home/jrebel.jar')

      agent = SJR::JRebel.resolve(
        enabled: true,
        agent_path: nil,
        env: { 'JREBEL_JAR' => env_jar, 'JREBEL_HOME' => File.dirname(home_jar) },
        home: dir
      )

      assert_equal env_jar, agent
    end
  end

  def test_runtime_reads_jrebel_home_from_the_effective_environment
    Dir.mktmpdir do |dir|
      jar = write_jar(dir, 'jrebel/jrebel.jar')

      agent = SJR::Runtime.new.resolve_jrebel(
        enabled: true,
        agent_path: nil,
        env: { 'JREBEL_HOME' => File.dirname(jar) }
      )

      assert_equal jar, agent
    end
  end

  def test_jrebel_home_prefers_native_agent_over_java_agent
    Dir.mktmpdir do |dir|
      home = File.join(dir, 'jrebel')
      jar = write_jar(dir, 'jrebel/jrebel.jar')
      native_agent = write_jar(dir, "jrebel/lib/#{native_agent_name}")

      agent = SJR::JRebel.resolve(enabled: true, agent_path: nil, env: { 'JREBEL_HOME' => home }, home: dir)

      assert_equal native_agent, agent
      refute_equal jar, agent
    end
  end

  def test_jrebel_home_finds_native_agent_library
    Dir.mktmpdir do |dir|
      native_agent = write_jar(dir, 'jrebel/lib/libjrebel64.dylib')

      agent = SJR::JRebel.resolve(
        enabled: true,
        agent_path: nil,
        env: { 'JREBEL_HOME' => File.join(dir, 'jrebel') },
        home: dir
      )

      assert_equal native_agent, agent
    end
  end

  def test_jrebel_lib_environment_variable_is_supported
    Dir.mktmpdir do |dir|
      native_agent = write_jar(dir, 'custom/libjrebel64.so')

      agent = SJR::JRebel.resolve(
        enabled: true,
        agent_path: nil,
        env: { 'JREBEL_LIB' => native_agent },
        home: dir
      )

      assert_equal native_agent, agent
    end
  end

  def test_jrebel_home_is_checked_after_jrebel_jar
    Dir.mktmpdir do |dir|
      home_jar = write_jar(dir, 'jrebel-home/jrebel.jar')
      dot_home_jar = write_jar(dir, '.jrebel/jrebel.jar')

      agent = SJR::JRebel.resolve(
        enabled: true,
        agent_path: nil,
        env: { 'JREBEL_HOME' => File.dirname(home_jar) },
        home: dir
      )

      assert_equal home_jar, agent
      refute_equal dot_home_jar, agent
    end
  end

  def test_dot_jrebel_home_is_checked_before_home_jrebel_directory
    Dir.mktmpdir do |dir|
      dot_home_jar = write_jar(dir, '.jrebel/jrebel.jar')
      write_jar(dir, 'jrebel/jrebel.jar')

      agent = SJR::JRebel.resolve(enabled: true, agent_path: nil, env: {}, home: dir)

      assert_equal dot_home_jar, agent
    end
  end

  def test_home_jrebel_directory_is_checked_last
    Dir.mktmpdir do |dir|
      home_jrebel_jar = write_jar(dir, 'jrebel/jrebel.jar')

      agent = SJR::JRebel.resolve(enabled: true, agent_path: nil, env: {}, home: dir)

      assert_equal home_jrebel_jar, agent
    end
  end

  def test_enabled_but_missing_agent_raises_clear_error
    Dir.mktmpdir do |dir|
      error = assert_raises(SJR::JRebel::MissingAgent) do
        SJR::JRebel.resolve(enabled: true, agent_path: nil, env: {}, home: dir)
      end

      assert_includes error.message, 'jrebel.agent_path'
      assert_includes error.message, 'JREBEL_JAR'
      assert_includes error.message, 'disable JRebel'
    end
  end

  private

  def native_agent_name
    host_os = RbConfig::CONFIG['host_os']
    return 'libjrebel64.dylib' if host_os.match?(/darwin/i)
    return 'libjrebel64.so' if host_os.match?(/linux/i)

    'jrebel64.dll'
  end

  def write_jar(root, relative_path)
    path = File.join(root, relative_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "jar\n")
    File.expand_path(path)
  end
end
