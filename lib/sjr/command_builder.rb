# frozen_string_literal: true

module SJR
  module CommandBuilder
    class UnsupportedJRebelAgent < StandardError; end

    module_function

    def build(jar:, java_opts:, app_args:, profile:, jrebel_agent:)
      command = ["java"]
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

    def jrebel_argument(agent)
      extension = File.extname(agent).downcase

      return "-javaagent:#{agent}" if extension == ".jar"
      return "-agentpath:#{agent}" if %w[.dylib .so .dll].include?(extension)

      raise UnsupportedJRebelAgent,
            "Unsupported JRebel agent path '#{agent}'. Use a .jar, .dylib, .so, or .dll agent."
    end

    private_class_method :jrebel_argument
    private_class_method :spring_profile_set?
  end
end
