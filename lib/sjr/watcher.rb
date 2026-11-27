# frozen_string_literal: true

module SJR
  class Watcher
    EXCLUDED_SEGMENTS = %w[target build .sjr].freeze

    def initialize(root:, paths:, command:, interval:, debounce: interval, env: {},
                   runner: method(:default_run), output: $stdout,
                   clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @root = root
      @paths = paths
      @command = command
      @interval = interval
      @debounce = debounce
      @env = env
      @runner = runner
      @output = output
      @clock = clock
      @snapshot = snapshot
      @dirty = false
      @last_change_at = nil
      @compiling = false
    end

    def run
      @output.puts "[sjr-watch] watching #{@paths.length} source paths (interval #{@interval}s, debounce #{@debounce}s)"
      @output.flush
      loop do
        sleep @interval
        tick
      end
    end

    def tick
      current = snapshot
      record_change(current) if changed?(current)
      compile_if_due
    end

    private

    def snapshot
      files.each_with_object({}) { |file, mtimes| mtimes[file] = File.mtime(file).to_f }
    end

    def files
      @paths.flat_map do |path|
        absolute = File.expand_path(path, @root)
        next [] unless File.directory?(absolute)

        Dir.glob(File.join(absolute, '**', '*'), File::FNM_DOTMATCH).select do |candidate|
          File.file?(candidate) && !ignored_file?(candidate)
        end
      end
    end

    def ignored_file?(candidate)
      relative = candidate.delete_prefix(@root + File::SEPARATOR)
      relative.split(File::SEPARATOR).any? { |segment| EXCLUDED_SEGMENTS.include?(segment) }
    end

    def changed?(current)
      current != @snapshot
    end

    def record_change(current)
      @snapshot = current
      @dirty = true
      @last_change_at = now
    end

    def compile_if_due
      return unless @dirty
      return if @compiling
      return if @last_change_at && (now - @last_change_at) < @debounce

      compile
    end

    def compile
      @compiling = true
      @dirty = false
      @last_change_at = nil
      @output.puts "[sjr-watch] running #{@command.join(' ')}"
      @output.flush
      success = @runner.call(@command, chdir: @root, output: @output, env: @env)
      @output.puts(success ? '[sjr-watch] compile succeeded' : '[sjr-watch] compile failed')
      @output.flush
      post_compile = snapshot
      record_change(post_compile) if changed?(post_compile)
    ensure
      @compiling = false
    end

    def now
      @clock.call
    end

    def default_run(command, chdir:, output:, env: {})
      system(env, *command, chdir:, out: output, err: output)
    end
  end
end
