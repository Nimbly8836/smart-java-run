# frozen_string_literal: true

require_relative 'lib/sjr/version'

Gem::Specification.new do |spec|
  spec.name = 'smart_java_run'
  spec.version = SJR::VERSION
  spec.authors = ['smart-java-run contributors']
  spec.summary = 'Run Spring Boot jar applications with lightweight local tooling.'
  spec.description = 'A small CLI for starting, stopping, inspecting, and tailing Spring Boot jar applications.'
  spec.license = 'MIT'
  spec.required_ruby_version = '>= 3.1'

  spec.files = Dir['bin/*', 'lib/**/*.rb']
  spec.bindir = 'bin'
  spec.executables = %w[sjr sjr-mcp]
  spec.require_paths = ['lib']

  spec.add_dependency 'dotenv', '~> 3.2'
  spec.add_dependency 'rexml', '~> 3.4', '>= 3.4.4'
  spec.add_dependency 'toml-rb'

  spec.add_development_dependency 'minitest'
  spec.add_development_dependency 'rake'
end
