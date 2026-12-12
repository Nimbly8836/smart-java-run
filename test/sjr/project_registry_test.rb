# frozen_string_literal: true

require 'test_helper'
require 'fileutils'
require 'tmpdir'

class SJRProjectRegistryTest < Minitest::Test
  def test_registers_updates_and_deduplicates_projects
    Dir.mktmpdir do |dir|
      registry_path = File.join(dir, 'registry', 'projects.json')
      project_a = File.join(dir, 'orders')
      project_b = File.join(dir, 'billing')
      FileUtils.mkdir_p([project_a, project_b])

      registry = SJR::ProjectRegistry.new(path: registry_path)
      registry.register(project_b, name: 'billing')
      registry.register(project_a, name: 'orders')
      registry.register(project_a, name: 'orders-v2')

      entries = registry.entries
      assert_equal [File.realpath(project_b), File.realpath(project_a)].sort, entries.map { |e| e[:root] }
      orders_entry = entries.find { |e| e[:root] == File.realpath(project_a) }
      assert_equal 'orders-v2', orders_entry[:name]
      refute_nil orders_entry[:last_seen_at]
    end
  end

  def test_register_preserves_existing_name_when_new_name_is_blank
    Dir.mktmpdir do |dir|
      registry = SJR::ProjectRegistry.new(path: File.join(dir, 'projects.json'))
      project = File.join(dir, 'orders')
      FileUtils.mkdir_p(project)

      registry.register(project, name: 'orders')
      registry.register(project, name: nil)

      assert_equal 'orders', registry.entries.first[:name]
    end
  end

  def test_prune_removes_missing_directories
    Dir.mktmpdir do |dir|
      registry = SJR::ProjectRegistry.new(path: File.join(dir, 'projects.json'))
      existing = File.join(dir, 'orders')
      missing = File.join(dir, 'deleted')
      FileUtils.mkdir_p([existing, missing])

      registry.register(existing, name: 'orders')
      registry.register(missing, name: 'deleted')
      FileUtils.rm_rf(missing)

      pruned = registry.prune!

      assert_equal 1, pruned.length
      assert_equal [File.realpath(existing)], registry.roots
    end
  end

  def test_unregister_removes_matching_root
    Dir.mktmpdir do |dir|
      registry = SJR::ProjectRegistry.new(path: File.join(dir, 'projects.json'))
      project = File.join(dir, 'orders')
      FileUtils.mkdir_p(project)

      registry.register(project, name: 'orders')
      assert_equal true, registry.unregister(project)
      assert_empty registry.entries
      assert_equal false, registry.unregister(project)
    end
  end

  def test_corrupted_registry_file_returns_empty_and_recovers_on_register
    Dir.mktmpdir do |dir|
      registry_path = File.join(dir, 'projects.json')
      File.write(registry_path, '{not valid json')
      project = File.join(dir, 'orders')
      FileUtils.mkdir_p(project)

      registry = SJR::ProjectRegistry.new(path: registry_path)
      assert_empty registry.entries

      registry.register(project, name: 'orders')
      assert_equal [File.realpath(project)], registry.roots
    end
  end
end
