# frozen_string_literal: true

module SJR
  module Services
    class StopService
      include RuntimeHelpers

      def initialize(project_root:, force: false, confirm: false, dependencies: SJR::Runtime.new)
        @project_root = File.expand_path(project_root)
        @force = force
        @confirm = confirm
        @dependencies = dependencies
      end

      def call
        return confirm_required unless @confirm

        project, config = prepare_project_and_config(@project_root)
        return no_project unless project

        app_manager = prepare_manager_for(project, config, nil, allow_missing_jar: true)
        watch_manager = prepare_watch_manager(project, config)
        watch_stopped = watch_manager.stop(force: @force)
        app_stopped = app_manager.stop(force: @force)

        SJR::ServiceResponse.ok(
          action: "stop",
          project_root: project.root,
          data: {
            app: { stopped: app_stopped == true },
            watch: { stopped: watch_stopped == true }
          }
        )
      rescue SJR::ProcessShutdown::TimedOut => error
        SJR::ServiceResponse.error(action: "stop", project_root: @project_root, code: "STOP_TIMEOUT", message: error.message)
      rescue SJR::ProcessManager::UnsafeProcess, SJR::WatchManager::UnsafeProcess, SystemCallError => error
        SJR::ServiceResponse.error(action: "stop", project_root: @project_root, code: "VALIDATION_ERROR", message: error.message)
      end

      private

      def confirm_required
        SJR::ServiceResponse.error(action: "stop", project_root: @project_root, code: "CONFIRM_REQUIRED", message: "confirm=true is required for stop")
      end

      def no_project
        SJR::ServiceResponse.error(action: "stop", project_root: @project_root, code: "NO_PROJECT_FOUND", message: "No Spring Boot project found")
      end
    end
  end
end
