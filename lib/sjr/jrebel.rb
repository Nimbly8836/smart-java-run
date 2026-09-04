# frozen_string_literal: true

require 'rbconfig'

module SJR
  module JRebel
    NATIVE_AGENT_NAMES = %w[
      libjrebel64.dylib
      libjrebel32.dylib
      libjrebel64.so
      libjrebel32.so
      jrebel64.dll
      jrebel32.dll
      libjrebel64.dll
      libjrebel32.dll
    ].freeze

    class MissingAgent < StandardError; end

    module_function

    def resolve(enabled:, agent_path:, env: ENV, home: Dir.home)
      return nil unless enabled

      candidates(agent_path, env, home).each do |path|
        expanded = File.expand_path(path)
        return expanded if File.file?(expanded)
      end

      raise MissingAgent,
            'JRebel is enabled but no agent was found. Set jrebel.agent_path, JREBEL_LIB, JREBEL_JAR, or JREBEL_HOME, or disable JRebel.'
    end

    def candidates(agent_path, env, home)
      jrebel_home = env['JREBEL_HOME']
      [
        agent_path,
        env['JREBEL_LIB'],
        env['JREBEL_JAR'],
        *native_candidates(jrebel_home),
        jrebel_home && File.join(jrebel_home, 'jrebel.jar'),
        jrebel_home && File.join(jrebel_home, 'lib', 'jrebel.jar'),
        File.join(home, '.jrebel', 'jrebel.jar'),
        File.join(home, 'jrebel', 'jrebel.jar')
      ].compact.reject(&:empty?)
    end

    def native_candidates(jrebel_home)
      return [] if jrebel_home.nil? || jrebel_home.empty?

      native_agent_names.flat_map do |name|
        [File.join(jrebel_home, name), File.join(jrebel_home, 'lib', name)]
      end
    end

    def native_agent_names
      host_os = RbConfig::CONFIG['host_os']
      return %w[libjrebel64.dylib libjrebel32.dylib] if host_os.match?(/darwin/i)
      return %w[libjrebel64.so libjrebel32.so] if host_os.match?(/linux/i)
      return %w[jrebel64.dll jrebel32.dll] if host_os.match?(/mswin|mingw|cygwin/i)

      NATIVE_AGENT_NAMES
    end
    private_class_method :native_agent_names, :candidates, :native_candidates
  end
end
