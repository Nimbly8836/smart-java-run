# frozen_string_literal: true

module SJR
  class ProjectPlan
    def initialize(project_root:, module_selector: nil, explicit_jar: nil, watch_backend: nil,
                   dependencies: SJR::Runtime.new)
      @project_root = File.expand_path(project_root)
      @module_selector = module_selector
      @explicit_jar = explicit_jar
      @watch_backend = watch_backend
      @dependencies = dependencies
    end

    def call
      project = @dependencies.find_project(@project_root)
      unless project
        return SJR::ServiceResponse.error(action: 'inspect', project_root: @project_root,
                                          code: 'NO_PROJECT_FOUND', message: 'No Spring Boot project found')
      end

      config = @dependencies.load_config(project.config_path)
      build_type = project.build_type
      modules = SJR::ModuleDiscovery.new(root: project.root, type: build_type).call
      selector = @module_selector || config.module_selector
      selected_module = select_module(modules, selector)
      return selected_module if selected_module.is_a?(Hash) && selected_module[:ok] == false

      scan_root = selected_module ? selected_module[:root] : project.root
      candidates = SJR::JarCandidateScanner.new(
        root: scan_root,
        explicit_jar: @explicit_jar,
        config_jar: config.jar
      ).call
      candidates = candidates.select { |candidate| candidate_matches_module?(candidate, selected_module, project.root) }
      selected_jar = selected_jar(candidates, project, config, selector)
      build_command = @dependencies.build_command(root: project.root, skip_tests: config.skip_tests)
      watch_command = @dependencies.watch_command(root: project.root, skip_tests: config.skip_tests)

      SJR::ServiceResponse.ok(
        action: 'inspect',
        project_root: project.root,
        data: {
          project: { root: project.root, type: build_type.to_s, config_path: project.config_path },
          modules: modules,
          selected_module: selected_module,
          jars: {
            candidates: candidates,
            selected: selected_jar,
            selection_reason: selection_reason(selected_jar, candidates, @explicit_jar, config.jar)
          },
          build: {
            tool: build_type.to_s,
            command: apply_module(build_command, build_type, selected_module),
            module_selector: selected_module && selected_module[:selector]
          },
          watch: watch_plan(config, build_type, selected_module, watch_command)
        }
      )
    rescue StandardError => e
      SJR::ServiceResponse.error(action: 'inspect', project_root: @project_root,
                                 code: 'VALIDATION_ERROR', message: e.message)
    end

    private

    def select_module(modules, selector)
      return nil if selector.nil? || selector.to_s.empty?

      selected = modules.find do |mod|
        [mod[:selector], mod[:path], mod[:name]].compact.map(&:to_s).include?(selector.to_s)
      end
      return selected if selected

      SJR::ServiceResponse.error(action: 'inspect', project_root: @project_root,
                                 code: 'MODULE_NOT_FOUND', message: "Module '#{selector}' was not found")
    end

    def candidate_matches_module?(candidate, selected_module, _project_root)
      return true unless selected_module

      module_root = File.expand_path(selected_module[:root])
      path = File.expand_path(candidate[:path])
      path.start_with?("#{module_root}#{File::SEPARATOR}") || path == module_root
    end

    def selected_jar(candidates, project, config, _selector)
      accepted = candidates.select { |candidate| candidate[:accepted] }
      return nil if accepted.empty?

      configured = [@explicit_jar, config.jar].compact.map { |path| File.expand_path(path, project.root) }
      configured_jar = accepted.find { |candidate| configured.include?(candidate[:path]) }
      return configured_jar[:path] if configured_jar

      boot = accepted.find { |candidate| candidate[:boot_repackaged] }
      return boot[:path] if boot

      accepted.first[:path]
    end

    def selection_reason(selected, candidates, explicit, configured)
      return 'no runnable JAR found' unless selected
      return 'explicit --jar' if explicit && File.expand_path(explicit) == selected
      return 'configured [app].jar' if configured && File.expand_path(configured) == selected

      candidate = candidates.find { |item| item[:path] == selected }
      candidate && candidate[:boot_repackaged] ? 'Spring Boot repackaged JAR' : 'first stable runnable JAR'
    end

    def apply_module(command, type, selected_module)
      return command unless command && selected_module

      case type.to_sym
      when :maven then [*command, '-pl', selected_module[:selector], '-am']
      when :gradle
        command.map do |part|
          if part == 'bootJar'
            "#{selected_module[:selector]}:bootJar"
          else
            (part == 'classes' ? "#{selected_module[:selector]}:classes" : part)
          end
        end
      else command
      end
    end

    def watch_plan(config, build_type, selected_module, watch_command)
      backend = @watch_backend || config.watch_backend
      backend = 'sjr_polling' if backend == 'auto'
      unless backend == 'sjr_polling' || (backend == 'gradle_continuous' && build_type.to_sym == :gradle)
        raise "Watch backend '#{backend}' is not available for #{build_type} projects"
      end

      command = apply_module(watch_command, build_type, selected_module)
      command = [*command, '--continuous'] if backend == 'gradle_continuous' && build_type.to_sym == :gradle
      {
        backend: backend,
        compile_mode: backend == 'gradle_continuous' ? 'gradle_continuous' : 'sjr_polling',
        restart_mode: config.watch_restart_mode,
        reload_mode: reload_mode(config),
        command:
      }
    end

    def reload_mode(config)
      return 'jrebel' if config.jrebel_enabled && config.watch_reload_mode == 'auto'
      return 'none' if config.watch_reload_mode == 'auto'

      config.watch_reload_mode
    end
  end
end
