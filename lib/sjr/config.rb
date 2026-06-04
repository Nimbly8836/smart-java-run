# frozen_string_literal: true

require "shellwords"
require "toml-rb"

module SJR
  class Config
    attr_reader :app_name, :jar, :build, :skip_tests, :daemon, :profiles, :java_opts, :app_args, :env,
                 :jrebel_enabled, :jrebel_agent_path, :pid_file, :log_file

    def self.load(path)
      data = path && File.exist?(path) ? TomlRB.load_file(path) : {}
      new(data)
    end

    def initialize(data)
      app = data.fetch("app", {})
      run = data.fetch("run", {})
      env = data.fetch("env", {})
      jrebel = data.fetch("jrebel", {})
      paths = data.fetch("paths", {})

      @app_name = value_or_default(app["name"], "app")
      @jar = optional_string(app["jar"])
      @build = value_or_default(app["build"], "auto")
      @skip_tests = app.key?("skip_tests") ? app["skip_tests"] : true
      @daemon = run.key?("daemon") ? run["daemon"] : nil
      @profiles = optional_string(run["profiles"])
      @java_opts = split_options(run["java_opts"])
      @app_args = split_options(run["app_args"])
      @env = stringify_env(env)
      @jrebel_enabled = jrebel.fetch("enabled", false)
      @jrebel_agent_path = optional_string(jrebel["agent_path"])
      @pid_file = value_or_default(paths["pid_file"], ".sjr/app.pid")
      @log_file = value_or_default(paths["log_file"], ".sjr/app.log")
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

    def stringify_env(env)
      env.to_h.transform_keys(&:to_s).transform_values(&:to_s)
    end
  end
end
