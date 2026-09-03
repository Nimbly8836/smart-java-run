# frozen_string_literal: true

module SJR
  module Services
    class InitService
      BASIC_WATCH_PATHS = ['src/main/java', 'src/main/resources'].freeze

      def initialize(project_root:, mode: 'basic', dry_run: false, confirm: false, overwrite: false)
        @project_root = File.expand_path(project_root)
        @mode = mode.to_s
        @dry_run = dry_run
        @confirm = confirm
        @overwrite = overwrite
      end

      def call
        return invalid_mode unless %w[basic smart].include?(@mode)

        config_path = File.join(@project_root, 'sjr.toml')
        return existing_config_error(config_path) if File.exist?(config_path) && !@overwrite
        return confirm_required if File.exist?(config_path) && @overwrite && !@confirm && !@dry_run

        data = build_data(config_path)
        write_config(config_path, data[:generated_config]) unless @dry_run
        SJR::ServiceResponse.ok(action: 'init', project_root: @project_root, data:)
      end

      private

      def build_data(config_path)
        if @mode == 'smart'
          watch = watch_details
          {
            config_path: config_path,
            project_type: watch[:project_type],
            watch:,
            generated_config: render_config(watch_paths: watch[:paths])
          }
        else
          {
            config_path: config_path,
            project_type: nil,
            watch: {
              inferred: false,
              paths: BASIC_WATCH_PATHS.dup,
              interval: 1.0,
              debounce: 10.0
            },
            generated_config: render_config(watch_paths: BASIC_WATCH_PATHS)
          }
        end
      end

      def watch_details
        result = WatchInferenceService.new(project_root: @project_root).call
        unless result[:ok]
          return { inferred: true, project_type: nil, paths: BASIC_WATCH_PATHS.dup, interval: 1.0,
                   debounce: 10.0 }
        end

        {
          inferred: true,
          project_type: result[:data][:project_type],
          paths: result[:data][:paths],
          interval: 1.0,
          debounce: 10.0
        }
      end

      def render_config(watch_paths:)
        <<~TOML
          [app]
          name = "#{File.basename(@project_root)}"
          build = "auto"
          skip_tests = true

          [run]
          daemon = true
          java_opts = ""
          app_args = ""

          [env]
          # Values here override variables from the project-root .env file.
          # SPRING_PROFILES_ACTIVE = "dev"
          # APP_ENV = "local"

          [jrebel]
          enabled = false
          agent_path = ""

          [watch]
          enabled = false
          command = ""
          paths = [#{watch_paths.map { |path| %("#{path}") }.join(', ')}]
          interval = 1.0
          debounce = 10.0
          pid_file = ".sjr/watch.pid"
          log_file = ".sjr/watch.log"

          [paths]
          pid_file = ".sjr/app.pid"
          log_file = ".sjr/app.log"
        TOML
      end

      def write_config(path, content)
        File.write(path, content)
      end

      def existing_config_error(config_path)
        SJR::ServiceResponse.error(action: 'init', project_root: @project_root, code: 'CONFIG_EXISTS',
                                   message: "Config already exists: #{config_path}")
      end

      def confirm_required
        SJR::ServiceResponse.error(action: 'init', project_root: @project_root, code: 'CONFIRM_REQUIRED',
                                   message: 'confirm=true is required to overwrite sjr.toml')
      end

      def invalid_mode
        SJR::ServiceResponse.error(action: 'init', project_root: @project_root, code: 'VALIDATION_ERROR',
                                   message: "Unsupported init mode: #{@mode}")
      end
    end
  end
end
