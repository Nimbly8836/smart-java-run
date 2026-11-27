# frozen_string_literal: true

require 'rexml/document'

module SJR
  module Services
    class WatchInferenceService
      FALLBACK_PATHS = ["src/main/java", "src/main/resources"].freeze
      SOURCE_PATTERNS = FALLBACK_PATHS.map { |path| "**/#{path}" }.freeze
      EXCLUDED_SEGMENTS = %w[target build .sjr].freeze

      def initialize(project_root:)
        @project_root = File.expand_path(project_root)
      end

      def call
        project = SJR::Project.find(@project_root)
        return SJR::ServiceResponse.error(action: "watch_inference", project_root: @project_root, code: "NO_PROJECT_FOUND", message: "No Spring Boot project found") unless project

        project_type = project.build_type
        SJR::ServiceResponse.ok(
          action: "watch_inference",
          project_root: project.root,
          data: {
            inferred: true,
            project_type: project_type,
            paths: infer_paths(project.root, project_type)
          }
        )
      end

      private

      def infer_paths(root, project_type)
        candidates = maven_source_candidates(root) if project_type == :maven
        return existing_paths(candidates, root) if candidates

        candidates = Dir.glob(SOURCE_PATTERNS, base: root).map { |path| File.join(root, path) }
        paths = existing_paths(candidates, root)
        paths.empty? ? FALLBACK_PATHS.select { |path| safe_relative_path(File.join(root, path), root) } : paths
      end

      def maven_source_candidates(root)
        root_pom = File.join(root, 'pom.xml')
        pending = [root_pom]
        visited = {}
        candidates = []

        until pending.empty?
          pom = pending.pop
          next if visited[pom]

          visited[pom] = true
          modules = read_maven_modules(pom, root, allow_stub: pom != root_pom)
          return nil if pom == root_pom && !modules
          next unless modules

          base = File.dirname(pom)
          candidates.concat(FALLBACK_PATHS.map { |path| File.join(base, path) })
          modules.each do |name|
            next if name.empty? || name.include?('${') || name.include?("\0")

            path = File.absolute_path(name, base)
            next unless path == root || safe_relative_path(path, root)

            pending << (File.directory?(path) ? File.join(path, 'pom.xml') : path)
          end
        end
        candidates
      end

      def read_maven_modules(pom, root, allow_stub:)
        return nil unless safe_relative_path(pom, root) && File.file?(pom)

        xml = File.read(pom, encoding: 'bom|utf-8')
        return nil if !xml.valid_encoding? || xml.include?("\0") || xml.match?(/<!DOCTYPE|<!ENTITY/i)
        # Preserve recursive discovery for the legacy empty root POM marker.
        return nil if !allow_stub && xml.match?(%r{\A\s*<project\s*/>\s*\z})

        model = REXML::Document.new(xml).root
        return nil unless model&.name == 'project'

        model.elements.to_a('*').select { |node| node.name == 'modules' && node.namespace == model.namespace }
             .flat_map { |node| node.elements.to_a('*') }
             .filter_map { |node| node.text&.strip if node.name == 'module' && node.namespace == model.namespace }
      rescue REXML::ParseException, SystemCallError, IOError
        nil
      end

      def existing_paths(candidates, root)
        candidates.filter_map do |path|
          relative = safe_relative_path(path, root)
          relative if relative && File.directory?(path)
        end.uniq.sort
      end

      def safe_relative_path(path, root)
        prefix = File.join(root, '')
        return nil unless path.start_with?(prefix) && path != root

        relative = path.delete_prefix(prefix)
        cursor = root
        relative.split(File::SEPARATOR).each do |segment|
          return nil if segment.start_with?('.') || EXCLUDED_SEGMENTS.include?(segment)

          cursor = File.join(cursor, segment)
          return nil if File.symlink?(cursor)
        end
        relative.start_with?('~') ? "./#{relative}" : relative
      end
    end
  end
end
