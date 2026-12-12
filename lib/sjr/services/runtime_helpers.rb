# frozen_string_literal: true

require 'shellwords'

module SJR
  module Services
    module RuntimeHelpers
      private

      def prepare_project_and_config(project_root)
        project = @dependencies.find_project(project_root)
        return [nil, nil] unless project

        config = @dependencies.load_config(project.config_path)
        @dependencies.register_project(project.root, name: config.app_name) if @dependencies.respond_to?(:register_project)
        [project, config]
      end

      def prepare_manager_for(project, config, explicit_jar = nil, allow_missing_jar: false, module_selector: nil)
        search_root = module_root(project, module_selector)
        jar = if allow_missing_jar
                @dependencies.find_jar(root: search_root, explicit_jar:,
                                       config_jar: config.jar)
              else
                manager_jar(
                  project, explicit_jar, config.jar, module_selector:
                )
              end
        @dependencies.process_manager(root: project.root, pid_file: config.pid_file, log_file: config.log_file, jar:)
      end

      def prepare_watch_manager(project, config)
        @dependencies.watch_manager(root: project.root, pid_file: config.watch_pid_file,
                                    log_file: config.watch_log_file)
      end

      def manager_jar(project, explicit_jar, config_jar, module_selector: nil)
        jar = @dependencies.find_jar(root: module_root(project, module_selector), explicit_jar:, config_jar:)
        raise 'No runnable jar found' unless jar

        jar
      end

      def environment_for(project, config)
        SJR::EnvironmentLoader.load(root: project.root, overrides: config.env)
      end

      def build(project, config, env:, module_selector: nil, jrebel: nil)
        return unless config.build == 'auto'

        command = @dependencies.build_command(root: project.root, skip_tests: config.skip_tests)
        return unless command

        command = apply_module_command(command, project, module_selector)
        enabled = jrebel.nil? ? config.jrebel_enabled : jrebel
        SJR::MavenJRebel.prepare(project.root, command, project_type: project_type(project), enabled:)
        return if @dependencies.run_command(command, chdir: project.root, env:)

        raise 'Build failed; application was not started'
      end

      def prepare_java_command(project, config, env:, jar: nil, profile: nil, jrebel: nil, module_selector: nil)
        @dependencies.build_java_command(
          jar: manager_jar(project, jar, config.jar, module_selector:),
          java_opts: config.java_opts,
          app_args: config.app_args,
          profile: profile || config.profiles,
          jrebel_agent: @dependencies.resolve_jrebel(
            enabled: jrebel.nil? ? config.jrebel_enabled : jrebel,
            agent_path: config.jrebel_agent_path,
            env: ENV.to_h.merge(env)
          ),
          env: ENV.to_h.merge(env)
        )
      end

      def resolve_watch_command(project, config, module_selector: nil, backend: nil)
        if config.watch_command
          command = Shellwords.split(config.watch_command)
          return backend == 'gradle_continuous' ? [*command, '--continuous'] : command
        end

        command = @dependencies.watch_command(root: module_root(project, module_selector),
                                              skip_tests: config.skip_tests)
        raise 'Watch is enabled but no compile command could be inferred' unless command

        command = apply_module_command(command, project, module_selector)
        backend == 'gradle_continuous' ? [*command, '--continuous'] : command
      end

      def resolve_module(project, selector)
        return nil if selector.nil? || selector.to_s.empty?

        modules = SJR::ModuleDiscovery.new(root: project.root, type: project_type(project)).call
        module_info = modules.find do |item|
          [item[:selector], item[:path], item[:name]].compact.map(&:to_s).include?(selector.to_s)
        end
        return module_info if module_info

        raise "Module '#{selector}' was not found"
      end

      def module_root(project, selector)
        resolve_module(project, selector)&.fetch(:root) || project.root
      end

      def apply_module_command(command, project, selector)
        return command if command.nil? || selector.nil? || selector.to_s.empty?

        module_info = resolve_module(project, selector)
        case project_type(project).to_sym
        when :maven then [*command, '-pl', module_info[:selector], '-am']
        when :gradle
          command.map do |part|
            if part == 'bootJar'
              "#{module_info[:selector]}:bootJar"
            else
              (part == 'classes' ? "#{module_info[:selector]}:classes" : part)
            end
          end
        else command
        end
      end

      def project_type(project)
        project.respond_to?(:build_type) ? project.build_type : project.type
      end

      def resolve_watch_backend(project, config, override)
        backend = override || (config.watch_backend if config.respond_to?(:watch_backend)) || 'auto'
        return 'sjr_polling' if backend == 'auto'
        return backend if backend == 'sjr_polling'
        return backend if backend == 'gradle_continuous' && project_type(project).to_sym == :gradle

        raise "Watch backend '#{backend}' is not available for #{project_type(project)} projects"
      end

      def dangerous_watch_path?(path)
        path.to_s.split(File::SEPARATOR).any? { |segment| %w[target build .sjr].include?(segment) }
      end

      def normalize_status(status)
        status.to_s
      end
    end
  end
end
