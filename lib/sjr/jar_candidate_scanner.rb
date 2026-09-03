# frozen_string_literal: true

module SJR
  class JarCandidateScanner
    EXCLUDED_KINDS = {
      sources: /-sources\.jar\z/,
      javadoc: /-javadoc\.jar\z/,
      plain: /-plain\.jar\z/,
      original: /\Aoriginal-.*\.jar\z/
    }.freeze

    def initialize(root:, explicit_jar: nil, config_jar: nil)
      @root = File.expand_path(root)
      @explicit_jar = explicit_jar
      @config_jar = config_jar
    end

    def call
      paths = [
        *@configured_paths,
        *Dir.glob(File.join(@root, 'target', '*.jar')),
        *Dir.glob(File.join(@root, 'build', 'libs', '*.jar')),
        *Dir.glob(File.join(@root, '**', 'target', '*.jar')),
        *Dir.glob(File.join(@root, '**', 'build', 'libs', '*.jar'))
      ].uniq

      paths.sort.map { |path| candidate(path) }
    end

    private

    def configured_paths
      [@explicit_jar, @config_jar].filter_map do |path|
        next if path.nil? || path.to_s.empty?

        File.expand_path(path, @root)
      end
    end

    def candidate(path)
      name = File.basename(path)
      excluded_kind = EXCLUDED_KINDS.find { |_kind, pattern| name.match?(pattern) }
      boot_repackaged = File.file?("#{path}.original")
      accepted = excluded_kind.nil? && File.file?(path)
      reason = if !File.file?(path)
                 'file not found'
               elsif excluded_kind
                 "#{excluded_kind.first} JAR"
               elsif boot_repackaged
                 'Spring Boot repackaged JAR (.jar.original present)'
               else
                 'runnable JAR'
               end

      {
        path: File.expand_path(path),
        name:,
        kind: excluded_kind&.first || :runnable,
        boot_repackaged:,
        accepted:,
        reason:
      }
    end
  end
end
