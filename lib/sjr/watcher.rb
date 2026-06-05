# frozen_string_literal: true

module SJR
  class Watcher
    def initialize(root:, paths:, command:, interval:, runner: method(:default_run), output: $stdout)
      @root = root
      @paths = paths
      @command = command
      @interval = interval
      @runner = runner
      @output = output
      @snapshot = snapshot
      @compiling = false
    end

    def run
      loop do
        sleep @interval
        tick
      end
    end

    def tick
      current = snapshot
      changed = changed?(current)
      @snapshot = current
      compile if changed
    end

    private

    def snapshot
      files.each_with_object({}) { |file, mtimes| mtimes[file] = File.mtime(file).to_f }
    end

    def files
      @paths.flat_map do |path|
        absolute = File.expand_path(path, @root)
        next [] unless File.directory?(absolute)

        Dir.glob(File.join(absolute, "**", "*"), File::FNM_DOTMATCH).select { |candidate| File.file?(candidate) }
      end
    end

    def changed?(current)
      current != @snapshot
    end

    def compile
      return if @compiling

      @compiling = true
      @output.puts "[sjr-watch] running #{@command.join(" ")}"
      @runner.call(@command, chdir: @root, output: @output)
    ensure
      @compiling = false
    end

    def default_run(command, chdir:, output:)
      system(*command, chdir:, out: output, err: output)
    end
  end
end
