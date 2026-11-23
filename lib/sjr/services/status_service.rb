# frozen_string_literal: true

module SJR
  module Services
    class StatusService
      include RuntimeHelpers

      def initialize(project_root:, dependencies: SJR::Runtime.new)
        @project_root = File.expand_path(project_root)
        @dependencies = dependencies
      end

      def call
        project, config = prepare_project_and_config(@project_root)
        return no_project unless project

        manager = prepare_manager_for(project, config, nil, allow_missing_jar: true)
        watch_manager = prepare_watch_manager(project, config)
        app_details = manager.status_details
        SJR::ServiceResponse.ok(
          action: "status",
          project_root: project.root,
          data: {
            app: app_details.merge(status: normalize_status(app_details[:status]), log_path: manager.log_path),
            watch: {
              status: normalize_status(watch_manager.status),
              log_path: watch_manager.log_path,
              enabled: config.watch_enabled
            },
            config: {
              path: project.config_path || File.join(project.root, "sjr.toml"),
              exists: !!project.config_path
            }
          }
        )
      rescue StandardError => error
        service_error("status", error, project_root: @project_root)
      end

      private

      def no_project
        SJR::ServiceResponse.error(action: "status", project_root: @project_root, code: "NO_PROJECT_FOUND", message: "No Spring Boot project found")
      end

      def service_error(action, error, project_root:)
        SJR::ServiceResponse.error(action:, project_root:, code: "VALIDATION_ERROR", message: error.message)
      end
    end
  end
end
