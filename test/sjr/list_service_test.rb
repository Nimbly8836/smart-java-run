# frozen_string_literal: true

require 'test_helper'
require 'fileutils'
require 'tmpdir'

class SJRListServiceTest < Minitest::Test
  def test_directory_list_reports_live_ports_and_configured_fallbacks_and_registers_projects
    Dir.mktmpdir do |dir|
      orders_dir = File.join(dir, 'orders')
      billing_dir = File.join(dir, 'billing')
      gateway_dir = File.join(dir, 'gateway')
      FileUtils.mkdir_p([orders_dir, billing_dir, gateway_dir])

      write_config(orders_dir, <<~TOML)
        [app]
        name = "orders"
        [run]
        app_args = "--server.port=8081"
      TOML

      write_config(billing_dir, <<~TOML)
        [app]
        name = "billing"
        [env]
        SERVER_PORT = "8082"
      TOML

      write_config(gateway_dir, <<~TOML)
        [app]
        name = "gateway"
      TOML
      File.write(File.join(gateway_dir, '.env'), "SERVER_PORT=8083\n")

      registry = SJR::ProjectRegistry.new(path: File.join(dir, 'registry.json'))
      deps = FakeDependencies.new(
        registry:,
        app_states: {
          orders_dir => { status: :running, pid: 1001, listening_ports: [8081, 9091] },
          billing_dir => { status: :stopped, pid: nil, listening_ports: [] },
          gateway_dir => { status: :stopped, pid: nil, listening_ports: [] }
        },
        watch_states: {
          orders_dir => { status: :running, pid: 1002 }
        }
      )

      result = SJR::Services::ListService.new(project_root: dir, global: false, dependencies: deps).call

      assert_equal true, result[:ok]
      assert_equal 'directory', result[:data][:scope]
      assert_equal({ total: 3, running: 1, stopped: 2, watching: 1 }, result[:data][:summary])

      by_name = result[:data][:projects].each_with_object({}) { |item, memo| memo[item[:name]] = item }

      assert_equal 'running', by_name['orders'][:status]
      assert_equal 1001, by_name['orders'][:pid]
      assert_equal 'running', by_name['orders'][:watch_status]
      assert_equal 1002, by_name['orders'][:watch_pid]
      assert_equal [8081, 9091], by_name['orders'][:ports]
      assert_equal 'listening', by_name['orders'][:port_source]
      assert_equal 8081, by_name['orders'][:configured_port]

      assert_equal 'stopped', by_name['billing'][:status]
      assert_nil by_name['billing'][:pid]
      assert_equal [8082], by_name['billing'][:ports]
      assert_equal 'configured', by_name['billing'][:port_source]

      assert_equal 'stopped', by_name['gateway'][:status]
      assert_equal [8083], by_name['gateway'][:ports]
      assert_equal 'configured', by_name['gateway'][:port_source]

      assert_equal [File.realpath(billing_dir), File.realpath(gateway_dir), File.realpath(orders_dir)], registry.roots
    end
  end

  def test_running_app_falls_back_to_configured_port_or_reports_unavailable
    Dir.mktmpdir do |dir|
      starting_dir = File.join(dir, 'starting')
      no_lsof_dir = File.join(dir, 'no-lsof')
      FileUtils.mkdir_p([starting_dir, no_lsof_dir])

      write_config(starting_dir, <<~TOML)
        [app]
        name = "starting"
        [run]
        app_args = "--server.port 8090"
      TOML

      write_config(no_lsof_dir, <<~TOML)
        [app]
        name = "no-lsof"
      TOML

      deps = FakeDependencies.new(
        app_states: {
          starting_dir => { status: :running, pid: 2001, listening_ports: [] },
          no_lsof_dir => { status: :running, pid: 2002, listening_ports: nil }
        }
      )

      result = SJR::Services::ListService.new(project_root: dir, global: false, dependencies: deps).call
      by_name = result[:data][:projects].each_with_object({}) { |item, memo| memo[item[:name]] = item }

      assert_equal [8090], by_name['starting'][:ports]
      assert_equal 'configured', by_name['starting'][:port_source]

      assert_equal [], by_name['no-lsof'][:ports]
      assert_equal 'unavailable', by_name['no-lsof'][:port_source]
      assert_nil by_name['no-lsof'][:listening_ports]
    end
  end

  def test_global_list_merges_registry_and_running_processes_without_duplicates
    Dir.mktmpdir do |dir|
      stopped_dir = File.join(dir, 'stopped-app')
      running_dir = File.join(dir, 'running-app')
      deleted_dir = File.join(dir, 'deleted-app')
      FileUtils.mkdir_p([stopped_dir, running_dir, deleted_dir])

      write_config(stopped_dir, "[app]\nname = \"stopped-app\"\n[env]\nSERVER_PORT = \"8080\"\n")
      write_config(running_dir, "[app]\nname = \"running-app\"\n")

      registry = SJR::ProjectRegistry.new(path: File.join(dir, 'registry.json'))
      registry.register(stopped_dir, name: 'stopped-app')
      registry.register(deleted_dir, name: 'deleted-app')
      FileUtils.rm_rf(deleted_dir)

      deps = FakeDependencies.new(
        registry:,
        app_states: {
          stopped_dir => { status: :stopped, pid: nil, listening_ports: [] },
          running_dir => { status: :running, pid: 3001, listening_ports: [9001] }
        },
        global_entries: [
          { pid: 3001, type: 'app', name: 'running-app', status: :running, root: running_dir,
            jar: File.join(running_dir, 'target/running.jar'), listening_ports: [9001] }
        ]
      )

      result = SJR::Services::ListService.new(global: true, prune: true, dependencies: deps).call

      assert_equal true, result[:ok]
      assert_equal 'global', result[:data][:scope]
      assert_equal 1, result[:data][:pruned].length
      assert_equal %w[running-app stopped-app], result[:data][:projects].map { |p| p[:name] }.sort
      assert_equal [File.realpath(running_dir), File.realpath(stopped_dir)].sort, registry.roots

      running_only = SJR::Services::ListService.new(global: true, running_only: true, dependencies: deps).call
      assert_equal ['running-app'], running_only[:data][:projects].map { |p| p[:name] }
    end
  end

  private

  def write_config(dir, content)
    File.write(File.join(dir, 'sjr.toml'), content)
  end

  class FakeDependencies
    attr_reader :project_registry

    def initialize(registry: nil, app_states: {}, watch_states: {}, global_entries: [])
      @project_registry = registry
      @app_states = app_states.transform_keys { |k| canonical(k) }
      @watch_states = watch_states.transform_keys { |k| canonical(k) }
      @global_entries = global_entries
    end

    def find_project(start_dir)
      SJR::Project.find(start_dir)
    end

    def find_projects(start_dir)
      SJR::Project.find_all(start_dir)
    end

    def global_processes
      @global_entries
    end

    def load_config(path)
      SJR::Config.load(path)
    end

    def find_jar(root:, explicit_jar:, config_jar:)
      SJR::Detectors.find_jar(root:, explicit_jar:, config_jar:)
    end

    def process_manager(root:, **_args)
      state = @app_states[canonical(root)] || { status: :stopped, pid: nil, listening_ports: [] }
      Struct.new(:details) do
        def status
          details[:status]
        end

        def status_details
          details
        end
      end.new(state)
    end

    def watch_manager(root:, **_args)
      state = @watch_states[canonical(root)] || { status: :stopped, pid: nil }
      Struct.new(:details) do
        def status
          details[:status]
        end

        def status_details
          details
        end
      end.new(state)
    end

    private

    def canonical(path)
      expanded = File.expand_path(path)
      File.exist?(expanded) ? File.realpath(expanded) : expanded
    end
  end
end
