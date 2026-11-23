# frozen_string_literal: true

require 'test_helper'
require 'shellwords'
require 'tmpdir'

class SJRListeningPortsTest < Minitest::Test
  def test_returns_sorted_unique_ports_from_socket_names
    output = <<~LSOF
      p#{Process.pid}
      f3
      n127.0.0.1:10000
      f4
      n[::1]:443
      f5
      n*:8080 (LISTEN)
      f6
      n[::]:10000
      f7:9000
      nmissing-port
      n*:http
      n*:0
      n*:65536
      n127.0.0.1:1234->127.0.0.1:4321
    LSOF

    with_lsof(output:) do
      assert_equal [443, 8080, 10_000], SJR::ListeningPorts.call(Process.pid)
    end
  end

  def test_returns_empty_when_lsof_finds_no_matches
    with_lsof(exit_code: 1) do
      assert_equal [], SJR::ListeningPorts.call(Process.pid)
    end
  end

  def test_returns_nil_when_lsof_reports_an_error
    with_lsof(error: 'lsof: permission denied', exit_code: 1) do
      assert_nil SJR::ListeningPorts.call(Process.pid)
    end
  end

  def test_returns_nil_on_other_unsuccessful_exits
    with_lsof(exit_code: 2) do
      assert_nil SJR::ListeningPorts.call(Process.pid)
    end
  end

  def test_returns_nil_when_lsof_is_missing
    with_lsof(exit_code: nil) do
      assert_nil SJR::ListeningPorts.call(Process.pid)
    end
  end

  private

  def with_lsof(output: '', error: '', exit_code: 0)
    original_path = ENV['PATH']
    Dir.mktmpdir do |dir|
      if exit_code
        executable = File.join(dir, 'lsof')
        File.write(executable, <<~SH)
          #!/bin/sh
          [ "$#" -eq 7 ] && [ "$1" = -nP ] && [ "$2" = -a ] && [ "$3" = -p ] &&
            [ "$4" = #{Process.pid} ] && [ "$5" = -iTCP ] && [ "$6" = -sTCP:LISTEN ] &&
            [ "$7" = -Fn ] || exit 99
          printf '%s' #{Shellwords.escape(output)}
          printf '%s' #{Shellwords.escape(error)} >&2
          exit #{exit_code}
        SH
        File.chmod(0o755, executable)
      end
      ENV['PATH'] = dir
      yield
    end
  ensure
    ENV['PATH'] = original_path
  end
end
