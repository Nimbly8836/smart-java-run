# frozen_string_literal: true

require 'test_helper'
require 'tmpdir'

class SJRGlobalProcessScannerTest < Minitest::Test
  Project = Struct.new(:root, :config_path, keyword_init: true)
  Config = Struct.new(:app_name, :pid_file, :log_file, :jar, :watch_pid_file, :watch_log_file, keyword_init: true)

  def test_lists_running_app_and_watcher_for_projects_found_from_process_cwds
    Dir.mktmpdir do |dir|
      project = Project.new(root: dir, config_path: File.join(dir, 'sjr.toml'))
      config = Config.new(app_name: 'orders', pid_file: '.sjr/app.pid', log_file: '.sjr/app.log', jar: nil,
                          watch_pid_file: '.sjr/watch.pid', watch_log_file: '.sjr/watch.log')
      app = fake_manager(dir, '.sjr/app.pid', '.sjr/app.pid.jar', 123, :running, '/workspace/orders.jar')
      watcher = fake_manager(dir, '.sjr/watch.pid', nil, 124, :running, nil)
      enumerator = Class.new do
        define_method(:call) { [{ pid: 123, command: 'java' }, { pid: 124, command: 'sjr watcher' }] }
        define_method(:cwd) { |_pid| dir }
      end.new

      scanner = SJR::GlobalProcessScanner.new(
        process_enumerator: enumerator,
        project_finder: ->(_root) { project },
        config_loader: ->(_path) { config },
        jar_finder: ->(**_args) { nil },
        process_manager_factory: ->(**_args) { app },
        watch_manager_factory: ->(**_args) { watcher }
      )
      entries = scanner.call

      assert_equal(%w[app watch], entries.map { |entry| entry[:type] })
      assert_equal([123, 124], entries.map { |entry| entry[:pid] })
      assert_equal '/workspace/orders.jar', entries.first[:jar]
    end
  end

  def test_includes_listening_ports_from_status_details
    Dir.mktmpdir do |dir|
      project = Project.new(root: dir, config_path: File.join(dir, 'sjr.toml'))
      config = Config.new(app_name: 'orders', pid_file: '.sjr/app.pid', log_file: '.sjr/app.log', jar: nil,
                          watch_pid_file: '.sjr/watch.pid', watch_log_file: '.sjr/watch.log')
      app = fake_manager(dir, '.sjr/app.pid', '.sjr/app.pid.jar', 123, :running, '/workspace/orders.jar',
                         listening_ports: [8080, 9000])
      watcher = fake_manager(dir, '.sjr/watch.pid', nil, 124, :stopped, nil)
      enumerator = Class.new do
        define_method(:call) { [{ pid: 123, command: 'java -jar orders.jar' }] }
        define_method(:cwd) { |_pid| dir }
      end.new

      scanner = SJR::GlobalProcessScanner.new(
        process_enumerator: enumerator,
        project_finder: ->(_root) { project },
        config_loader: ->(_path) { config },
        jar_finder: ->(**_args) { nil },
        process_manager_factory: ->(**_args) { app },
        watch_manager_factory: ->(**_args) { watcher }
      )
      entries = scanner.call

      assert_equal 1, entries.length
      assert_equal [8080, 9000], entries.first[:listening_ports]
    end
  end

  private

  def fake_manager(root, pid_file, jar_file, pid, state, jar, listening_ports: nil)
    manager = if listening_ports.nil?
                Struct.new(:status).new(state)
              else
                Struct.new(:status, :pid, :listening_ports) do
                  def status_details
                    { status:, pid:, listening_ports: }
                  end
                end.new(state, pid, listening_ports)
              end
    manager.instance_variable_set(:@pid_file, File.join(root, pid_file))
    manager.instance_variable_set(:@jar_file, jar_file && File.join(root, jar_file))
    FileUtils.mkdir_p(File.dirname(manager.instance_variable_get(:@pid_file)))
    File.write(manager.instance_variable_get(:@pid_file), pid.to_s)
    File.write(manager.instance_variable_get(:@jar_file), jar) if jar_file
    manager
  end
end
