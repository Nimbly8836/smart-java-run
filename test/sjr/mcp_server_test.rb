# frozen_string_literal: true

require "test_helper"
require "json"
require "tmpdir"
require "fileutils"

class SJRMCPServerTest < Minitest::Test
  def test_initialize_returns_server_capabilities
    server = SJR::MCP::Server.new(service_factory: FakeServiceFactory.new)

    response = server.handle_request({ "id" => 1, "method" => "initialize", "params" => {} })

    assert_equal 1, response["id"]
    assert_equal "tools", response["result"]["capabilities"].keys.first
    assert_equal "sjr-mcp", response["result"]["serverInfo"]["name"]
  end

  def test_tools_list_returns_sjr_tools
    server = SJR::MCP::Server.new(service_factory: FakeServiceFactory.new)

    response = server.handle_request({ "id" => 2, "method" => "tools/list", "params" => {} })
    names = response["result"]["tools"].map { |tool| tool["name"] }

    assert_includes names, "sjr_init"
    assert_includes names, "sjr_start"
    assert_includes names, "sjr_status"
    assert_includes names, "sjr_logs"
  end

  def test_tools_call_dispatches_to_service_and_returns_structured_content
    server = SJR::MCP::Server.new(service_factory: FakeServiceFactory.new)

    response = server.handle_request(
      {
        "id" => 3,
        "method" => "tools/call",
        "params" => {
          "name" => "sjr_status",
          "arguments" => { "projectRoot" => "/tmp/demo" }
        }
      }
    )

    assert_equal 3, response["id"]
    assert_equal true, response["result"]["structuredContent"]["ok"]
    assert_equal "status", response["result"]["structuredContent"]["action"]
    assert_includes response["result"]["content"][0]["text"], '"ok":true'
  end

  def test_discover_reports_automatic_jrebel_mapping_and_watch_paths
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'pom.xml'), '<project><modules><module>biz</module></modules></project>')
      File.write(File.join(root, 'sjr.toml'), "[jrebel]\nenabled = true\n")
      FileUtils.mkdir_p(File.join(root, 'biz/src/main/java'))
      File.write(File.join(root, 'biz/pom.xml'), '<project/>')

      response = SJR::MCP::Server.new.handle_request(
        'id' => 4, 'method' => 'tools/call',
        'params' => { 'name' => 'sjr_discover', 'arguments' => { 'projectRoot' => root } }
      )
      data = response.dig('result', 'structuredContent', 'data')

      refute_nil data, response.inspect
      assert_equal ['biz/src/main/java'], data.dig('watch', 'paths')
      assert_equal true, data.dig('watch', 'inferred')
      assert_equal true, data.dig('watch', 'enabled')
      assert_equal 'maven_classes', data.dig('jrebel', 'mapping')
      refute File.exist?(File.join(root, 'biz/target/classes/rebel.xml'))
    end
  end

  class FakeServiceFactory
    def init(**args)
      -> { { ok: true, action: "init", project_root: "/tmp/demo", data: args, warnings: [], error: nil } }
    end

    def start(**args)
      -> { { ok: true, action: "start", project_root: "/tmp/demo", data: args, warnings: [], error: nil } }
    end

    def stop(**args)
      -> { { ok: true, action: "stop", project_root: "/tmp/demo", data: args, warnings: [], error: nil } }
    end

    def restart(**args)
      -> { { ok: true, action: "restart", project_root: "/tmp/demo", data: args, warnings: [], error: nil } }
    end

    def status(**args)
      -> { { ok: true, action: "status", project_root: "/tmp/demo", data: { app: { status: "running" } }, warnings: [], error: nil } }
    end

    def logs(**args)
      -> { { ok: true, action: "logs", project_root: "/tmp/demo", data: args, warnings: [], error: nil } }
    end
  end
end
