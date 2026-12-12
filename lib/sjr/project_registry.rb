# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'time'

module SJR
  # Persists known SJR project roots so global listing can show both running and stopped projects.
  class ProjectRegistry
    VERSION = 1

    attr_reader :path

    def self.default_path
      env_path = ENV['SJR_REGISTRY_PATH'].to_s.strip
      return File.expand_path(env_path) unless env_path.empty?

      File.join(Dir.home, '.sjr', 'projects.json')
    rescue ArgumentError
      nil
    end

    def initialize(path: self.class.default_path)
      @path = path
    end

    def entries
      load_entries.sort_by { |entry| entry[:root] }
    end

    def roots
      entries.map { |entry| entry[:root] }
    end

    def register(root, name: nil)
      return nil if @path.nil? || root.nil? || root.to_s.strip.empty?

      canonical = canonical_root(root)
      current = load_entries
      existing = current.find { |entry| entry[:root] == canonical }
      resolved_name = name.to_s.strip
      resolved_name = existing[:name] if resolved_name.empty? && existing
      resolved_name = nil if resolved_name.to_s.empty?

      updated_entry = {
        root: canonical,
        name: resolved_name,
        last_seen_at: Time.now.utc.iso8601
      }

      if existing
        current.map! { |entry| entry[:root] == canonical ? updated_entry : entry }
      else
        current << updated_entry
      end

      save_entries(current)
      updated_entry
    rescue SystemCallError, JSON::ParserError
      nil
    end

    def unregister(root)
      return false if @path.nil? || root.nil? || root.to_s.strip.empty?

      canonical = canonical_root(root)
      current = load_entries
      remaining = current.reject { |entry| entry[:root] == canonical }
      return false if remaining.length == current.length

      save_entries(remaining)
      true
    rescue SystemCallError, JSON::ParserError
      false
    end

    def prune!
      return [] if @path.nil?

      current = load_entries
      kept, removed = current.partition { |entry| File.directory?(entry[:root]) }
      save_entries(kept) unless removed.empty?
      removed.map { |entry| entry[:root] }
    rescue SystemCallError, JSON::ParserError
      []
    end

    private

    def canonical_root(root)
      expanded = File.expand_path(root)
      File.exist?(expanded) ? File.realpath(expanded) : expanded
    rescue SystemCallError
      File.expand_path(root)
    end

    def load_entries
      return [] if @path.nil? || !File.file?(@path)

      data = JSON.parse(File.read(@path))
      return [] unless data.is_a?(Hash) && data['projects'].is_a?(Array)

      data['projects'].filter_map do |item|
        next unless item.is_a?(Hash)

        root = item['root'].to_s.strip
        next if root.empty?

        {
          root: canonical_root(root),
          name: item['name']&.to_s,
          last_seen_at: item['last_seen_at']&.to_s
        }
      end.uniq { |entry| entry[:root] }
    rescue JSON::ParserError, SystemCallError
      []
    end

    def save_entries(list)
      FileUtils.mkdir_p(File.dirname(@path))
      payload = {
        'version' => VERSION,
        'projects' => list.sort_by { |entry| entry[:root] }.map do |entry|
          {
            'root' => entry[:root],
            'name' => entry[:name],
            'last_seen_at' => entry[:last_seen_at]
          }
        end
      }
      tmp_path = "#{@path}.tmp.#{Process.pid}.#{object_id}"
      File.write(tmp_path, "#{JSON.pretty_generate(payload)}\n")
      File.rename(tmp_path, @path)
    ensure
      FileUtils.rm_f(tmp_path) if tmp_path && File.exist?(tmp_path)
    end
  end
end
