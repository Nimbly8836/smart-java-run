# frozen_string_literal: true

module SJR
  class ModuleDiscovery
    def initialize(root:, type:)
      @root = File.expand_path(root)
      @type = type.to_sym
      @type = inferred_type if @type == :configured
    end

    def call
      case @type
      when :maven then maven_modules
      when :gradle then gradle_modules
      else []
      end
    end

    private

    def inferred_type
      return :maven if File.file?(File.join(@root, 'pom.xml')) || File.file?(File.join(@root, 'mvnw'))
      return :gradle if %w[build.gradle build.gradle.kts gradlew settings.gradle settings.gradle.kts].any? do |name|
        File.file?(File.join(@root, name))
      end

      :configured
    end

    def maven_modules
      pom = File.join(@root, 'pom.xml')
      return [] unless File.file?(pom)

      content = File.read(pom)
      modules_block = content[%r{<modules\b[^>]*>(.*?)</modules>}m, 1].to_s
      modules_block.scan(%r{<module\b[^>]*>\s*([^<]+?)\s*</module>}m).filter_map do |match|
        relative = match.first.strip
        next if relative.empty?

        path = File.expand_path(relative, @root)
        {
          path: relative,
          root: path,
          selector: relative,
          name: maven_artifact_id(path) || relative
        }
      end
    rescue SystemCallError
      []
    end

    def maven_artifact_id(module_root)
      pom = File.join(module_root, 'pom.xml')
      return nil unless File.file?(pom)

      content = File.read(pom)
      content[%r{<artifactId\b[^>]*>\s*([^<]+?)\s*</artifactId>}m, 1]&.strip
    rescue SystemCallError
      nil
    end

    def gradle_modules
      settings = %w[settings.gradle settings.gradle.kts]
                 .map { |name| File.join(@root, name) }
                 .find { |path| File.file?(path) }
      return [] unless settings

      content = File.read(settings)
      content.scan(/^\s*include(?:Project)?\s*(?:\(([^)]*)\)|([^\n]+))/).flat_map do |match|
        match.compact.first.scan(/['"](:[^'"]+|[^'"]+)['"]/).map(&:first)
      end.uniq.map do |selector|
        normalized = selector.start_with?(':') ? selector : ":#{selector}"
        relative = normalized.delete_prefix(':').tr(':', File::SEPARATOR)
        {
          path: relative,
          root: File.expand_path(relative, @root),
          selector: normalized,
          name: normalized
        }
      end
    end
  end
end
