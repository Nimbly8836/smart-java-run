# frozen_string_literal: true

module SJR
  module JRebel
    class MissingAgent < StandardError; end

    module_function

    def resolve(enabled:, agent_path:, env: ENV, home: Dir.home)
      return nil unless enabled

      candidates(agent_path, env, home).each do |path|
        expanded = File.expand_path(path)
        return expanded if File.file?(expanded)
      end

      raise MissingAgent,
            "JRebel is enabled but no agent jar was found. Set jrebel.agent_path, set JREBEL_JAR, or disable JRebel."
    end

    def candidates(agent_path, env, home)
      [
        agent_path,
        env["JREBEL_JAR"],
        env["JREBEL_HOME"] && File.join(env["JREBEL_HOME"], "jrebel.jar"),
        File.join(home, ".jrebel", "jrebel.jar"),
        File.join(home, "jrebel", "jrebel.jar")
      ].compact.reject(&:empty?)
    end
    private_class_method :candidates
  end
end
