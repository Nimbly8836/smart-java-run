# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "fileutils"
require "tmpdir"
require "minitest/autorun"
require "sjr"

if ENV["SJR_REGISTRY_PATH"].to_s.strip.empty?
  test_registry_dir = Dir.mktmpdir("sjr-test-registry")
  ENV["SJR_REGISTRY_PATH"] = File.join(test_registry_dir, "projects.json")
  at_exit { FileUtils.rm_rf(test_registry_dir) }
end
