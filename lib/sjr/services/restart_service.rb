# frozen_string_literal: true

module SJR
  module Services
    class RestartService
      include RuntimeHelpers

      def initialize(project_root:, watch: nil, profile: nil, jar: nil, jrebel: nil, confirm: false,
                     module_selector: nil, watch_backend: nil,
                     dependencies: SJR::Runtime.new, watch_inference: nil)
        @project_root = File.expand_path(project_root)
        @watch = watch
        @profile = profile
        @jar = jar
        @jrebel = jrebel
        @module_selector = module_selector
        @watch_backend = watch_backend
        @confirm = confirm
        @dependencies = dependencies
        @watch_inference = watch_inference
      end

      def call
        return confirm_required unless @confirm

        project, config = prepare_project_and_config(@project_root)
        return no_project unless project

        module_selector = @module_selector || (config.module_selector if config.respond_to?(:module_selector))
        resolve_module(project, module_selector)
        watch_requested = if @watch.nil?
                            config.watch_enabled || (@jrebel.nil? ? config.jrebel_enabled : @jrebel)
                          else
                            @watch
                          end
        watch_plan = if watch_requested
                       StartService.new(project_root: project.root, watch: true, module_selector:, watch_backend: @watch_backend,
                                        dependencies: @dependencies, watch_inference: @watch_inference).send(
                                          :resolve_watch_plan, project, config, module_selector:
                                        )
                     else
                       { enabled: false }
                     end
        return watch_plan if watch_plan.is_a?(Hash) && watch_plan[:ok] == false

        env = environment_for(project, config)
        build(project, config, env:, module_selector:, jrebel: @jrebel)
        app_manager = prepare_manager_for(project, config, @jar, module_selector:)
        watch_manager = prepare_watch_manager(project, config)
        java_command = prepare_java_command(project, config, env:, jar: @jar, profile: @profile, jrebel: @jrebel,
                                                             module_selector:)
        watch_manager.stop
        app_manager.stop
        app_pid = app_manager.start_daemon(java_command, env:)

        watch_data = { restarted: false, enabled: false, inferred: false, backend: nil, paths: [] }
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
            restarted: true,
            enabled: true,
            inferred: watch_plan[:inferred],
            backend: watch_plan[:backend],
            pid: watch_pid,
            paths: watch_plan[:paths],
            log_path: watch_manager.log_path
          }
        end

        SJR::ServiceResponse.ok(
          action: 'restart',
          project_root: project.root,
          data: {
            app: {
              restarted: true,
              pid: app_pid,
              log_path: app_manager.log_path
            },
            watch: watch_data
          }
        )
      rescue SJR::ProcessShutdown::TimedOut => error
        SJR::ServiceResponse.error(action: 'restart', project_root: @project_root, code: 'STOP_TIMEOUT',
                                   message: "Restart aborted: #{error.message}")
      rescue StandardError => e
        code = e.message == 'No runnable jar found' ? 'NO_RUNNABLE_JAR' : 'VALIDATION_ERROR'
        SJR::ServiceResponse.error(action: 'restart', project_root: @project_root, code:, message: e.message)
      end

      private

      def confirm_required
        SJR::ServiceResponse.error(action: 'restart', project_root: @project_root, code: 'CONFIRM_REQUIRED',
                                   message: 'confirm=true is required for restart')
      end

      def no_project
        SJR::ServiceResponse.error(action: 'restart', project_root: @project_root, code: 'NO_PROJECT_FOUND',
                                   message: 'No Spring Boot project found')
      end
    end
  end
end
