# frozen_string_literal: true

module SJR
  module Services
    class LogsService
      include RuntimeHelpers

      def initialize(project_root:, target: "app", tail: nil, level: nil, dependencies: SJR::Runtime.new)
        @project_root = File.expand_path(project_root)
        @target = target.to_s
        @tail = tail
        @level = level
        @dependencies = dependencies
      end

      def call
        project, config = prepare_project_and_config(@project_root)
        return no_project unless project

        manager = @target == "watch" ? prepare_watch_manager(project, config) : prepare_manager_for(project, config, nil, allow_missing_jar: true)
        return invalid_target unless %w[app watch].include?(@target)
        return missing_log(manager.log_path, project.root) unless File.file?(manager.log_path)

        lines = File.readlines(manager.log_path, chomp: true)
        lines = filter_lines(lines)
        lines = lines.last(@tail) if @tail
        SJR::ServiceResponse.ok(
          action: "logs",
          project_root: project.root,
          data: {
            target: @target,
            log_path: manager.log_path,
            lines: lines
          }
        )
      end

      private

      def filter_lines(lines)
        return lines unless @level

        pattern = /\b#{Regexp.escape(@level)}\b/i
        lines.select { |line| line.match?(pattern) }
      end

      def no_project
        SJR::ServiceResponse.error(action: "logs", project_root: @project_root, code: "NO_PROJECT_FOUND", message: "No Spring Boot project found")
      end

      def invalid_target
        SJR::ServiceResponse.error(action: "logs", project_root: @project_root, code: "VALIDATION_ERROR", message: "Unsupported log target: #{@target}")
      end

      def missing_log(path, project_root)
        SJR::ServiceResponse.error(action: "logs", project_root:, code: "VALIDATION_ERROR", message: "Log file not found: #{path}")
      end
    end
  end
end
