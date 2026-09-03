# frozen_string_literal: true

module SJR
  module CommandBuilder
    class UnsupportedJRebelAgent < StandardError; end

    module_function

    def build(jar:, java_opts:, app_args:, profile:, jrebel_agent:, env: ENV,
              command_runner: method(:default_command_runner), executable_checker: File.method(:executable?))
      command = [resolve_java(env:, command_runner:, executable_checker:)]
      command << jrebel_argument(jrebel_agent) if jrebel_agent
      command.concat(java_opts)
      command.concat(["-jar", jar])
      command << "--spring.profiles.active=#{profile}" if profile && !spring_profile_set?(app_args)
      command.concat(app_args)
      command
    end

    def spring_profile_set?(app_args)
      app_args.any? { |arg| arg == "--spring.profiles.active" || arg.start_with?("--spring.profiles.active=") }
    end

    def resolve_java(env:, command_runner:, executable_checker:)
      java_home = env["JAVA_HOME"].to_s.strip
      if !java_home.empty?
        java_from_home = File.join(java_home, "bin", "java")
        return java_from_home if executable_checker.call(java_from_home)
      end

      mise_java = command_runner.call("mise", "which", "java").to_s.strip
      return mise_java if !mise_java.empty? && executable_checker.call(mise_java)

      "java"
    rescue StandardError
      "java"
    end

    def default_command_runner(*command)
      IO.popen(command, err: File::NULL, &:read)
    rescue StandardError
      ""
    end

    def jrebel_argument(agent)
      extension = File.extname(agent).downcase

      return "-javaagent:#{agent}" if extension == ".jar"
      return "-agentpath:#{agent}" if %w[.dylib .so .dll].include?(extension)

      raise UnsupportedJRebelAgent,
            "Unsupported JRebel agent path '#{agent}'. Use a .jar, .dylib, .so, or .dll agent."
    end

    private_class_method :resolve_java
    private_class_method :default_command_runner
    private_class_method :jrebel_argument
    private_class_method :spring_profile_set?
  end
end
