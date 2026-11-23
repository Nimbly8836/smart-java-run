# frozen_string_literal: true

require 'open3'

module SJR
  # Looks up local TCP listening ports for a process using lsof.
  module ListeningPorts
    # The caller is responsible for verifying the PID's identity first.
    def self.call(pid)
      output, error, status = Open3.capture3('lsof', '-nP', '-a', '-p', pid.to_s, '-iTCP', '-sTCP:LISTEN', '-Fn')

      # lsof exits 1 without output when the selection matches nothing.
      return [] if status.exitstatus == 1 && output.empty? && error.empty?
      return nil unless status.success?

      parse_ports(output)
    rescue SystemCallError
      nil
    end

    def self.parse_ports(output)
      output.each_line.filter_map do |line|
        port = line.chomp[/\An[^\s>]+:([0-9]+)(?: \(LISTEN\))?\z/, 1]&.to_i
        port if port&.between?(1, 65_535)
      end.uniq.sort
    end
    private_class_method :parse_ports
  end
end
