# frozen_string_literal: true

require 'json'

module SJR
  module MCP
    class Server
      PROTOCOL_VERSION = '2024-11-05'

      def initialize(input: $stdin, output: $stdout, service_factory: DefaultServiceFactory.new)
        @input = input
        @output = output
        @service_factory = service_factory
      end

      def run
        while (message = read_message)
          response = handle_request(message)
          write_message(response) if response
        end
      end

      def handle_request(message)
        case message['method']
        when 'initialize'
          success_response(message['id'], {
                             'protocolVersion' => PROTOCOL_VERSION,
                             'capabilities' => { 'tools' => {} },
                             'serverInfo' => { 'name' => 'sjr-mcp', 'version' => SJR::VERSION }
                           })
        when 'notifications/initialized'
          nil
        when 'tools/list'
          success_response(message['id'], { 'tools' => tools })
        when 'tools/call'
          handle_tool_call(message)
        else
          error_response(message['id'], -32_601, "Method not found: #{message['method']}")
        end
      end

      private

      def handle_tool_call(message)
        params = message.fetch('params', {})
        name = params['name']
        arguments = underscore_keys(params.fetch('arguments', {}))
        service = dispatch_service(name, arguments)
        result = service.call
        success_response(message['id'], {
                           'content' => [{ 'type' => 'text', 'text' => JSON.generate(result) }],
                           'structuredContent' => stringify_keys(result),
                           'isError' => result[:ok] != true
                         })
      rescue StandardError => e
        error_response(message['id'], -32_000, e.message)
      end

      def dispatch_service(name, arguments)
        case name
        when 'sjr_init' then @service_factory.init(**arguments)
        when 'sjr_start' then @service_factory.start(**arguments)
        when 'sjr_stop' then @service_factory.stop(**arguments)
        when 'sjr_restart' then @service_factory.restart(**arguments)
        when 'sjr_status' then @service_factory.status(**arguments)
        when 'sjr_logs' then @service_factory.logs(**arguments)
        when 'sjr_discover' then @service_factory.discover(**arguments)
        when 'sjr_list' then @service_factory.list(**arguments)
        else
          raise "Unknown tool: #{name}"
        end
      end

      def tools
        [
          tool('sjr_init', 'Initialize sjr.toml with basic or smart defaults', init_schema),
          tool('sjr_start', 'Start the Spring Boot app in daemon mode', start_schema),
          tool('sjr_stop', 'Stop the managed app and watcher', stop_schema),
          tool('sjr_restart', 'Restart the managed app and watcher', restart_schema),
          tool('sjr_status', 'Inspect managed app and watcher status', status_schema),
          tool('sjr_logs', 'Read recent app or watcher logs', logs_schema),
          tool('sjr_discover', 'Inspect project, JARs, build, inferred watch paths, and JRebel mapping plan', discover_schema),
          tool('sjr_list', 'List SJR projects with status, watcher state, PIDs, and listening/configured ports', list_schema)
        ]
      end

      def tool(name, description, schema)
        { 'name' => name, 'description' => description, 'inputSchema' => schema }
      end

      def init_schema
        {
          'type' => 'object',
          'properties' => {
            'projectRoot' => { 'type' => 'string' },
            'mode' => { 'type' => 'string', 'enum' => %w[basic smart] },
            'dryRun' => { 'type' => 'boolean' },
            'confirm' => { 'type' => 'boolean' },
            'overwrite' => { 'type' => 'boolean' }
          }
        }
      end

      def start_schema
        {
          'type' => 'object',
          'properties' => {
            'projectRoot' => { 'type' => 'string' },
            'watch' => { 'type' => 'boolean' },
            'profile' => { 'type' => 'string' },
            'daemon' => { 'type' => 'boolean' },
            'jrebel' => { 'type' => 'boolean' },
            'jar' => { 'type' => %w[string null] },
            'module' => { 'type' => %w[string null] },
            'watchBackend' => { 'type' => %w[string null] }
          }
        }
      end

      def stop_schema
        {
          'type' => 'object',
          'properties' => {
            'projectRoot' => { 'type' => 'string' },
            'force' => { 'type' => 'boolean' },
            'confirm' => { 'type' => 'boolean' }
          }
        }
      end

      def restart_schema
        {
          'type' => 'object',
          'properties' => {
            'projectRoot' => { 'type' => 'string' },
            'watch' => { 'type' => 'boolean' },
            'profile' => { 'type' => 'string' },
            'jar' => { 'type' => %w[string null] },
            'jrebel' => { 'type' => 'boolean' },
            'module' => { 'type' => %w[string null] },
            'watchBackend' => { 'type' => %w[string null] },
            'confirm' => { 'type' => 'boolean' }
          }
        }
      end

      def status_schema
        {
          'type' => 'object',
          'properties' => {
            'projectRoot' => { 'type' => 'string' }
          }
        }
      end

      def discover_schema
        {
          'type' => 'object',
          'properties' => {
            'projectRoot' => { 'type' => 'string' },
            'module' => { 'type' => %w[string null] },
            'jar' => { 'type' => %w[string null] },
            'watchBackend' => { 'type' => %w[string null] }
          }
        }
      end

      def logs_schema
        {
          'type' => 'object',
          'properties' => {
            'projectRoot' => { 'type' => 'string' },
            'target' => { 'type' => 'string', 'enum' => %w[app watch] },
            'tail' => { 'type' => 'integer' },
            'level' => { 'type' => 'string' }
          }
        }
      end

      def list_schema
        {
          'type' => 'object',
          'properties' => {
            'projectRoot' => { 'type' => %w[string null] },
            'global' => { 'type' => 'boolean' },
            'runningOnly' => { 'type' => 'boolean' },
            'prune' => { 'type' => 'boolean' }
          }
        }
      end

      def read_message
        headers = {}
        loop do
          line = @input.gets
          return nil if line.nil?

          line = line.chomp
          break if line.empty?

          key, value = line.split(':', 2)
          headers[key.downcase] = value.to_s.strip
        end

        length = headers['content-length'].to_i
        return nil if length <= 0

        JSON.parse(@input.read(length))
      end

      def write_message(message)
        body = JSON.generate(message)
        @output.write("Content-Length: #{body.bytesize}\r\n\r\n#{body}")
        @output.flush if @output.respond_to?(:flush)
      end

      def success_response(id, result)
        {
          'jsonrpc' => '2.0',
          'id' => id,
          'result' => result
        }
      end

      def error_response(id, code, message)
        {
          'jsonrpc' => '2.0',
          'id' => id,
          'error' => {
            'code' => code,
            'message' => message
          }
        }
      end

      def underscore_keys(value)
        case value
        when Array
          value.map { |item| underscore_keys(item) }
        when Hash
          value.each_with_object({}) do |(key, item), memo|
            memo[underscore_key(key).to_sym] = underscore_keys(item)
          end
        else
          value
        end
      end

      def underscore_key(key)
        key.to_s.gsub(/([A-Z])/, '_\\1').downcase.sub(/^_/, '')
      end

      def stringify_keys(value)
        case value
        when Array
          value.map { |item| stringify_keys(item) }
        when Hash
          value.each_with_object({}) do |(key, item), memo|
            memo[key.to_s] = stringify_keys(item)
          end
        else
          value
        end
      end

      class DefaultServiceFactory
        def init(**args)
          SJR::Services::InitService.new(project_root: args.delete(:project_root) || Dir.pwd, **args)
        end

        def start(**args)
          SJR::Services::StartService.new(project_root: args.delete(:project_root) || Dir.pwd, **args)
        end

        def stop(**args)
          SJR::Services::StopService.new(project_root: args.delete(:project_root) || Dir.pwd, **args)
        end

        def restart(**args)
          SJR::Services::RestartService.new(project_root: args.delete(:project_root) || Dir.pwd, **args)
        end

        def status(**args)
          SJR::Services::StatusService.new(project_root: args.delete(:project_root) || Dir.pwd, **args)
        end

        def logs(**args)
          SJR::Services::LogsService.new(project_root: args.delete(:project_root) || Dir.pwd, **args)
        end

        def discover(**args)
          SJR::ProjectPlan.new(
            project_root: args.delete(:project_root) || Dir.pwd,
            module_selector: args.delete(:module),
            explicit_jar: args.delete(:jar),
            watch_backend: args.delete(:watch_backend),
            **args
          )
        end

        def list(**args)
          project_root = args.delete(:project_root)
          global = args.key?(:global) ? args.delete(:global) : project_root.nil?
          SJR::Services::ListService.new(
            project_root: project_root || Dir.pwd,
            global:,
            running_only: args.delete(:running_only) == true,
            prune: args.delete(:prune) == true,
            **args
          )
        end
      end
    end
  end
end
