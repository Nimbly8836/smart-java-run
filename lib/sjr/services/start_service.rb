# frozen_string_literal: true

module SJR
  module Services
    class StartService
      include RuntimeHelpers

      def initialize(project_root:, watch: nil, daemon: true, profile: nil, jar: nil, jrebel: nil,
                     module_selector: nil, watch_backend: nil,
                     dependencies: SJR::Runtime.new, watch_inference: nil)
        @project_root = File.expand_path(project_root)
        @watch = watch
        @daemon = daemon
        @profile = profile
        @jar = jar
        @jrebel = jrebel
        @module_selector = module_selector
        @watch_backend = watch_backend
        @dependencies = dependencies
        @watch_inference = watch_inference
      end

      def call
        return non_daemon_error unless @daemon

        project, config = prepare_project_and_config(@project_root)
        return no_project unless project

        module_selector = @module_selector || (config.module_selector if config.respond_to?(:module_selector))
        resolve_module(project, module_selector)
        app_manager = prepare_manager_for(project, config, @jar, allow_missing_jar: true, module_selector:)
        return already_running(project.root, 'app is already running') if app_manager.running?

        watch_plan = resolve_watch_plan(project, config, module_selector:)
        return watch_plan if watch_plan.is_a?(Hash) && watch_plan[:ok] == false

        watch_manager = prepare_watch_manager(project, config) if watch_plan[:enabled]
        if watch_plan[:enabled] && watch_manager.running?
          return already_running(project.root,
                                 'watcher is already running')
        end

        env = environment_for(project, config)
        build(project, config, env:, module_selector:, jrebel: @jrebel)
        app_manager = prepare_manager_for(project, config, @jar, module_selector:)
        java_command = prepare_java_command(project, config, env:, jar: @jar, profile: @profile, jrebel: @jrebel,
                                                             module_selector:)
        app_pid = app_manager.start_daemon(java_command, env:)

        watch_data = { enabled: false, started: false, inferred: false, backend: nil, paths: [] }
        if watch_plan[:enabled]
          watch_pid = watch_manager.start_daemon(
            watch_plan[:command],
            paths: watch_plan[:paths],
            interval: config.watch_interval,
            debounce: config.watch_debounce,
            env:,
            backend: watch_plan[:backend]
          )
          watch_data = {
            enabled: true,
            started: true,
            inferred: watch_plan[:inferred],
            backend: watch_plan[:backend],
            pid: watch_pid,
            log_path: watch_manager.log_path,
            paths: watch_plan[:paths]
          }
        end

        SJR::ServiceResponse.ok(
          action: 'start',
          project_root: project.root,
          data: {
            app: {
              started: true,
              pid: app_pid,
              log_path: app_manager.log_path
            },
            watch: watch_data
          }
        )
      rescue SJR::ProcessManager::AlreadyRunning, SJR::WatchManager::AlreadyRunning => e
        already_running(@project_root, e.message)
      rescue StandardError => e
        map_runtime_error('start', e, project_root: @project_root)
      end

      private

      def resolve_watch_plan(project, config, module_selector: nil)
        enabled = @watch.nil? ? (config.watch_enabled || effective_jrebel_enabled?(config)) : @watch
        return { enabled: false } unless enabled

        paths = if config.watch_paths_configured?
                  config.watch_paths
                else
                  inference = call_watch_inference(project.root)
                  return inference unless inference[:ok]

                  inference[:data][:paths]
                end

        dangerous = paths.find { |path| dangerous_watch_path?(path) }
        if dangerous
          return SJR::ServiceResponse.error(action: 'start', project_root: project.root, code: 'WATCH_PATH_INVALID',
                                            message: "Watch path '#{dangerous}' is not allowed because it can trigger compile loops")
        end

        backend = resolve_watch_backend(project, config, @watch_backend)
        command = resolve_watch_command(project, config, module_selector:, backend:)
        {
          backend: backend,
          enabled: true,
          inferred: !config.watch_paths_configured?,
          paths: paths,
          command: command
        }
      rescue StandardError => e
        SJR::ServiceResponse.error(action: 'start', project_root: project.root, code: 'WATCH_COMMAND_UNAVAILABLE',
                                   message: e.message)
      end

      def call_watch_inference(project_root)
        return @watch_inference.call(project_root) if @watch_inference.respond_to?(:call)

        WatchInferenceService.new(project_root:).call
      end

      def effective_jrebel_enabled?(config)
        @jrebel.nil? ? config.jrebel_enabled : @jrebel
      end

      def no_project
        SJR::ServiceResponse.error(action: 'start', project_root: @project_root, code: 'NO_PROJECT_FOUND',
                                   message: 'No Spring Boot project found')
      end

      def already_running(project_root, message)
        SJR::ServiceResponse.error(action: 'start', project_root:, code: 'ALREADY_RUNNING', message: message)
      end

      def non_daemon_error
        SJR::ServiceResponse.error(action: 'start', project_root: @project_root, code: 'VALIDATION_ERROR',
                                   message: 'MCP start only supports daemon mode')
      end

      def map_runtime_error(action, error, project_root:)
        code = error.message == 'No runnable jar found' ? 'NO_RUNNABLE_JAR' : 'VALIDATION_ERROR'
        SJR::ServiceResponse.error(action:, project_root:, code:, message: error.message)
      end
    end
  end
end
