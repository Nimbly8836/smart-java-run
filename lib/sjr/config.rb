# frozen_string_literal: true

require 'shellwords'
require 'toml-rb'

module SJR
  class Config
    attr_reader :app_name, :module_selector, :jar, :build, :skip_tests, :daemon, :profiles, :java_opts, :app_args, :env,
                :jrebel_enabled, :jrebel_agent_path, :pid_file, :log_file,
                :watch_enabled, :watch_backend, :watch_reload_mode, :watch_restart_mode, :watch_command, :watch_paths, :watch_interval, :watch_debounce,
                :watch_pid_file, :watch_log_file, :watch_paths_configured

    def self.load(path)
      data = path && File.exist?(path) ? TomlRB.load_file(path) : {}
      new(data)
    end

    def initialize(data)
      app = data.fetch('app', {})
      run = data.fetch('run', {})
      env = data.fetch('env', {})
      jrebel = data.fetch('jrebel', {})
      paths = data.fetch('paths', {})
      watch = data.fetch('watch', {})

      @app_name = value_or_default(app['name'], 'app')
      @module_selector = optional_string(app['module'])
      @jar = optional_string(app['jar'])
      @build = value_or_default(app['build'], 'auto')
      @skip_tests = app.key?('skip_tests') ? app['skip_tests'] : true
      @daemon = run.key?('daemon') ? run['daemon'] : nil
      @profiles = optional_string(run['profiles'])
      @java_opts = split_options(run['java_opts'])
      @app_args = split_options(run['app_args'])
      @env = stringify_env(env)
      @jrebel_enabled = jrebel.is_a?(Hash) ? jrebel.fetch('enabled', false) : jrebel == true
      @jrebel_agent_path = jrebel.is_a?(Hash) ? optional_string(jrebel['agent_path']) : nil
      @pid_file = value_or_default(paths['pid_file'], '.sjr/app.pid')
      @log_file = value_or_default(paths['log_file'], '.sjr/app.log')
      @watch_enabled = watch.fetch('enabled', false)
      @watch_backend = value_or_default(watch['backend'], 'auto')
      @watch_reload_mode = value_or_default(watch['reload_mode'], 'auto')
      @watch_restart_mode = value_or_default(watch['restart_mode'], 'none')
      @watch_command = optional_string(watch['command'])
      @watch_paths_configured = watch.key?('paths')
      @watch_paths = array_or_default(watch['paths'], ['src/main/java', 'src/main/resources'])
      @watch_interval = numeric_or_default(watch['interval'], 1.0)
      @watch_debounce = numeric_or_default(watch['debounce'], 1.0)
      @watch_pid_file = value_or_default(watch['pid_file'], '.sjr/watch.pid')
      @watch_log_file = value_or_default(watch['log_file'], '.sjr/watch.log')
    end

    def watch_paths_configured?
      @watch_paths_configured == true
    end

    private

    def optional_string(value)
      return nil if value.nil?

      string = value.to_s
      string.empty? ? nil : string
    end

    def value_or_default(value, default)
      value.nil? || value.to_s.empty? ? default : value
    end

    def split_options(value)
      return [] if value.nil? || value.to_s.empty?

      Shellwords.split(value.to_s)
    end

    def array_or_default(value, default)
      return default if value.nil?

      Array(value).map(&:to_s).reject(&:empty?)
    end

    def numeric_or_default(value, default)
      return default if value.nil? || value.to_s.empty?

      value.to_f
    end

    def stringify_env(env)
      env.to_h.transform_keys(&:to_s).transform_values(&:to_s)
    end
  end
end
