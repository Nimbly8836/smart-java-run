# frozen_string_literal: true

module SJR
  module Detectors
    EXCLUDED_JAR_PATTERNS = [
      /-sources\.jar\z/,
      /-javadoc\.jar\z/,
      /-plain\.jar\z/,
      /\Aoriginal-.*\.jar\z/
    ].freeze

    module_function

    def find_jar(root:, explicit_jar:, config_jar:)
      [explicit_jar, config_jar].each do |jar|
        path = absolute_path(root, jar)
        return path if path && File.file?(path)
      end

      find_runnable_jar(File.join(root, "target", "*.jar")) ||
        find_runnable_jar(File.join(root, "build", "libs", "*.jar")) ||
        find_runnable_jar(File.join(root, "**", "target", "*.jar"), prefer_boot: true) ||
        find_runnable_jar(File.join(root, "**", "build", "libs", "*.jar"), prefer_boot: true)
    end

    def build_command(root:, skip_tests: true)
      return maven_command("./mvnw", skip_tests:) if File.file?(File.join(root, "mvnw"))
      return maven_command("mvn", skip_tests:) if File.file?(File.join(root, "pom.xml"))
      return gradle_command("./gradlew", skip_tests:) if File.file?(File.join(root, "gradlew"))

      if File.file?(File.join(root, "build.gradle")) || File.file?(File.join(root, "build.gradle.kts"))
        return gradle_command("gradle", skip_tests:)
      end

      nil
    end

    def watch_command(root:, skip_tests: true)
      return maven_compile_command("./mvnw", skip_tests:) if File.file?(File.join(root, "mvnw"))
      return maven_compile_command("mvn", skip_tests:) if File.file?(File.join(root, "pom.xml"))
      return gradle_classes_command("./gradlew", skip_tests:) if File.file?(File.join(root, "gradlew"))

      if File.file?(File.join(root, "build.gradle")) || File.file?(File.join(root, "build.gradle.kts"))
        return gradle_classes_command("gradle", skip_tests:)
      end

      nil
    end

    def maven_command(executable, skip_tests:)
      command = [executable, "package"]
      command << "-DskipTests" if skip_tests
      command
    end
    private_class_method :maven_command

    def gradle_command(executable, skip_tests:)
      command = [executable, "bootJar"]
      command.concat(["-x", "test"]) if skip_tests
      command
    end
    private_class_method :gradle_command

    def maven_compile_command(executable, skip_tests:)
      command = [executable, "compile"]
      command << "-DskipTests" if skip_tests
      command
    end
    private_class_method :maven_compile_command

    def gradle_classes_command(executable, skip_tests:)
      command = [executable, "classes"]
      command.concat(["-x", "test"]) if skip_tests
      command
    end
    private_class_method :gradle_classes_command

    def absolute_path(root, path)
      return nil if path.nil? || path.empty?

      File.expand_path(path, root)
    end
    private_class_method :absolute_path

    def find_runnable_jar(pattern, prefer_boot: false)
      jars = Dir.glob(pattern).sort.select { |path| runnable_jar?(path) }
      jar = prefer_boot ? jars.find { |path| boot_repackaged_jar?(path) } || jars.first : jars.first
      jar&.then { |path| File.expand_path(path) }
    end
    private_class_method :find_runnable_jar

    def boot_repackaged_jar?(path)
      File.file?("#{path}.original")
    end
    private_class_method :boot_repackaged_jar?

    def runnable_jar?(path)
      name = File.basename(path)

      EXCLUDED_JAR_PATTERNS.none? { |pattern| name.match?(pattern) }
    end
    private_class_method :runnable_jar?
  end
end
