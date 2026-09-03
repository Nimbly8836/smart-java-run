# frozen_string_literal: true

require 'test_helper'
require 'tmpdir'

class SJREnvironmentLoaderTest < Minitest::Test
  def test_missing_dotenv_returns_only_configured_overrides
    Dir.mktmpdir do |dir|
      assert_equal({ 'APP_ENV' => 'local' },
                   SJR::EnvironmentLoader.load(root: dir, overrides: { 'APP_ENV' => 'local' }))
    end
  end

  def test_dotenv_overrides_shell_and_config_overrides_dotenv_without_mutating_env
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, '.env'), <<~DOTENV)
        BASE_URL=https://dotenv.example
        export MESSAGE="hello world"
        EXPANDED=${BASE_URL}/api
      DOTENV

      original = ENV['BASE_URL']
      ENV['BASE_URL'] = 'https://shell.example'

      loaded = SJR::EnvironmentLoader.load(
        root: dir,
        overrides: { 'MESSAGE' => 'configured', 'INLINE_ONLY' => 'yes' }
      )

      assert_equal 'https://dotenv.example', loaded['BASE_URL']
      assert_equal 'https://dotenv.example/api', loaded['EXPANDED']
      assert_equal 'configured', loaded['MESSAGE']
      assert_equal 'yes', loaded['INLINE_ONLY']
      assert_equal 'https://shell.example', ENV['BASE_URL']
    ensure
      original.nil? ? ENV.delete('BASE_URL') : ENV['BASE_URL'] = original
    end
  end
end
