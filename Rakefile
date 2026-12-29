# frozen_string_literal: true

require 'bundler/setup'
require 'bundler/gem_tasks'
require 'bump/tasks'

# move CHANGELOG.md "Unreleased" entries under the new version heading on bump
Bump.changelog = true

require 'rake/testtask'
Rake::TestTask.new do |t|
  t.test_files = FileList['test/**/*test.rb']
  t.warning = true
end

require 'rspec/core/rake_task'
RSpec::Core::RakeTask.new do |t|
  t.rspec_opts = '--warnings'
end

require 'rubocop/rake_task'
RuboCop::RakeTask.new(:rubocop)

task default: [:test, :spec, :rubocop]
