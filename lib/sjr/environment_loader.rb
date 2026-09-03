# frozen_string_literal: true

require 'dotenv'

module SJR
  class EnvironmentLoader
    class LoadError < StandardError; end

    def self.load(root:, overrides: {})
      path = File.join(root, '.env')
      dotenv = File.exist?(path) ? Dotenv.parse(path, overwrite: true) : {}
      dotenv.merge(overrides.to_h.transform_keys(&:to_s).transform_values(&:to_s))
    rescue Dotenv::FormatError
      raise LoadError, "Unable to parse environment file #{path}"
    rescue SystemCallError => e
      raise LoadError, "Unable to read environment file #{path}: #{e.message}"
    end
  end
end
