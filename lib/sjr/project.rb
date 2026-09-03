# frozen_string_literal: true

module SJR
  Project = Struct.new(:root, :config_path, :type, keyword_init: true) do
    MAVEN_FILES = ['pom.xml', 'mvnw'].freeze
    GRADLE_FILES = ['build.gradle', 'build.gradle.kts', 'gradlew', 'settings.gradle', 'settings.gradle.kts'].freeze

    def self.find(start_dir)
      directories = upward_directories(File.expand_path(start_dir))

      configured_root = directories.find { |dir| File.exist?(File.join(dir, 'sjr.toml')) }
      if configured_root
        return new(root: configured_root, config_path: File.join(configured_root, 'sjr.toml'), type: :configured)
      end

      build_root = directories.find { |dir| maven?(dir) || gradle?(dir) }
      return nil unless build_root

      new(root: build_root, config_path: nil, type: maven?(build_root) ? :maven : :gradle)
    end

    # Find explicitly configured SJR projects below a directory. Listing only
    # configured projects avoids treating every Maven/Gradle module as an app.
    def build_type
      return type unless type.to_sym == :configured

      return :maven if self.class.send(:maven?, root)
      return :gradle if self.class.send(:gradle?, root)

      :configured
    end

    def self.find_all(start_dir)
      root = File.expand_path(start_dir)
      return [] unless File.directory?(root)

      Dir.glob(File.join(root, '**', 'sjr.toml'))
         .select { |path| File.file?(path) }
         .map { |path| new(root: File.dirname(path), config_path: path, type: :configured) }
         .sort_by(&:root)
    end

    def self.upward_directories(start_dir)
      directories = []
      current = File.directory?(start_dir) ? start_dir : File.dirname(start_dir)

      loop do
        directories << current
        parent = File.dirname(current)
        break if parent == current

        current = parent
      end

      directories
    end
    private_class_method :upward_directories

    def self.maven?(dir)
      MAVEN_FILES.any? { |file| File.exist?(File.join(dir, file)) }
    end
    private_class_method :maven?

    def self.gradle?(dir)
      GRADLE_FILES.any? { |file| File.exist?(File.join(dir, file)) }
    end
    private_class_method :gradle?
  end
end
