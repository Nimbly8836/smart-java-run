# frozen_string_literal: true

module SJR
  class ProcessIdentity
    def initialize(process_helper:)
      @process_helper = process_helper
    end

    def metadata(pid:, jar:)
      token = start_token(pid)
      return nil unless token

      { 'version' => 1, 'pid' => pid, 'jar' => jar, 'start_token' => token }
    end

    def verify(record, pid)
      return :mismatched unless record.is_a?(Hash)
      return :mismatched unless record['pid'].to_i == pid
      return :mismatched if record['start_token'].to_s.empty?

      token = start_token(pid)
      return :unverifiable unless token

      token == record['start_token'] ? :matching : :mismatched
    end

    def available?
      @process_helper.respond_to?(:start_token)
    end

    private

    def start_token(pid)
      return nil unless @process_helper.respond_to?(:start_token)

      token = @process_helper.start_token(pid).to_s.strip
      token.empty? ? nil : token
    rescue StandardError
      nil
    end
  end
end
