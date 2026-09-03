# frozen_string_literal: true

module SJR
  module Services
    class WatchInferenceService
      FALLBACK_PATHS = ["src/main/java", "src/main/resources"].freeze
      SOURCE_PATTERNS = ["**/src/main/java", "**/src/main/resources"].freeze
      EXCLUDED_SEGMENTS = %w[target build .sjr].freeze

      def initialize(project_root:)
        @project_root = File.expand_path(project_root)
      end

      def call
        project = SJR::Project.find(@project_root)
        return SJR::ServiceResponse.error(action: "watch_inference", project_root: @project_root, code: "NO_PROJECT_FOUND", message: "No Spring Boot project found") unless project

        paths = infer_paths
        SJR::ServiceResponse.ok(
          action: "watch_inference",
          project_root: project.root,
          data: {
            inferred: true,
            project_type: normalized_project_type(project),
            paths: paths
          }
        )
      end

      private

      def infer_paths
        matches = SOURCE_PATTERNS.flat_map do |pattern|
          Dir.glob(File.join(@project_root, pattern)).select { |path| File.directory?(path) }
        end

        relative = matches.map { |path| relative_path(path) }
                          .reject { |path| excluded?(path) }
                          .uniq
                          .sort
        relative.empty? ? FALLBACK_PATHS.dup : relative
      end

      def relative_path(path)
        path.delete_prefix(@project_root + File::SEPARATOR)
      end

      def excluded?(path)
        path.split(File::SEPARATOR).any? { |segment| EXCLUDED_SEGMENTS.include?(segment) }
      end

      def normalized_project_type(project)
        project.type == :configured ? detect_type_from_root(project.root) : project.type
      end

      def detect_type_from_root(root)
        return :maven if File.exist?(File.join(root, "pom.xml")) || File.exist?(File.join(root, "mvnw"))
        return :gradle if File.exist?(File.join(root, "build.gradle")) || File.exist?(File.join(root, "build.gradle.kts")) || File.exist?(File.join(root, "gradlew"))

        :configured
      end
    end
  end
end
