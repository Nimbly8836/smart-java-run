# frozen_string_literal: true

require 'English'

module SJR
  class Runtime
    def find_project(start_dir)
      SJR::Project.find(start_dir)
    end

    def find_projects(start_dir)
      SJR::Project.find_all(start_dir)
    end

    def global_processes
      SJR::GlobalProcessScanner.new.call
    end

    def project_registry
      @project_registry ||= SJR::ProjectRegistry.new
    end

    def register_project(root, name: nil)
      project_registry.register(root, name:)
    end

    def load_config(path)
      SJR::Config.load(path)
    end

    def find_jar(root:, explicit_jar:, config_jar:)
      SJR::Detectors.find_jar(root:, explicit_jar:, config_jar:)
    end

    def build_command(root:, skip_tests: true)
      SJR::Detectors.build_command(root:, skip_tests:)
    end

    def watch_command(root:, skip_tests: true)
      SJR::Detectors.watch_command(root:, skip_tests:)
    end

    def resolve_jrebel(enabled:, agent_path:, env: ENV)
      SJR::JRebel.resolve(enabled:, agent_path:, env:)
    end

    def build_java_command(jar:, java_opts:, app_args:, profile:, jrebel_agent:, env: ENV)
      SJR::CommandBuilder.build(jar:, java_opts:, app_args:, profile:, jrebel_agent:, env:)
    end

    def process_manager(root:, pid_file:, log_file:, jar:)
      SJR::ProcessManager.new(root:, pid_file:, log_file:, jar:)
    end

    def watch_manager(root:, pid_file:, log_file:)
      SJR::WatchManager.new(root:, pid_file:, log_file:)
    end

    def run_command(command, chdir:, env: {})
      system(env, *command, chdir:, out: File::NULL, err: File::NULL)
    end

    def run_foreground(command, chdir:, env: {})
      system(env, *command, chdir:)
      $CHILD_STATUS&.exitstatus || 1
    end
  end
end
