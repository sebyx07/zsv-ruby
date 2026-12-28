# frozen_string_literal: true

require 'bundler/gem_tasks'
require 'rspec/core/rake_task'
require 'rake/extensiontask'
require 'rake_compiler_dock'

RSpec::Core::RakeTask.new(:spec)

# Precompiled gems are built with rake-compiler-dock, one docker image per
# platform, each holding a fat gem for every supported Ruby minor.
NATIVE_PLATFORMS = %w[
  x86_64-linux-gnu
  aarch64-linux-gnu
  x86_64-linux-musl
  aarch64-linux-musl
  x86_64-darwin
  arm64-darwin
].freeze
RakeCompilerDock.set_ruby_cc_version('>= 3.3')

GEMSPEC = Gem::Specification.load('zsv.gemspec')

# One compiled artifact per checkout (lib/zsv/zsv.so, built through tmp/): two builds at once
# corrupt each other, so a build holds an flock on ext/ until rake exits. bin/check holds the same
# lock for its whole run and says so in ZSV_BUILD_LOCKED. Declared before the extension's own
# tasks, so it runs before them.
BUILD_LOCK = File.open(File.join(__dir__, 'ext'))
task :build_lock do
  next if ENV['ZSV_BUILD_LOCKED'] == '1' || BUILD_LOCK.flock(File::LOCK_EX | File::LOCK_NB)

  puts 'Another build holds this checkout (one compiled artifact): waiting for it to finish.'
  BUILD_LOCK.flock(File::LOCK_EX)
end
task compile: :build_lock
task clean: :build_lock

Rake::ExtensionTask.new('zsv', GEMSPEC) do |ext|
  ext.lib_dir = 'lib/zsv'
  ext.cross_compile = true
  ext.cross_platform = NATIVE_PLATFORMS
  ext.cross_config_options << '--enable-cross-build'
end

task default: %i[compile spec]
task spec: :compile
task test: :spec
# Never package a vendored tree that does not match the pin (extconf.rb checks it for compile).
task build: %w[zsv:check package:modes]

desc 'Run benchmarks'
task bench: :compile do
  Dir['benchmark/**/*_bench.rb'].each do |bench|
    puts "\n=== Running #{File.basename(bench)} ===\n"
    ruby bench
  end
end

desc 'Clean build artifacts'
task :clean do
  sh 'rm -rf tmp pkg lib/zsv/*.{so,bundle} lib/zsv/[0-9]* ext/zsv/*.{o,so,bundle}'
end

namespace :gem do
  desc 'Print the Ruby minors the precompiled gems carry a binary for'
  task :native_rubies do
    versions = ENV.fetch('RUBY_CC_VERSION').split(':')
    puts versions.map { |version| Gem::Version.new(version) }.sort.map { |v| v.segments.first(2).join('.') }.join(' ')
  end

  desc "Build precompiled gems into pkg/ for #{NATIVE_PLATFORMS.join(', ')} (needs docker)"
  task native: NATIVE_PLATFORMS.map { |platform| "gem:native:#{platform}" }

  NATIVE_PLATFORMS.each do |platform|
    desc "Build the precompiled #{platform} gem into pkg/ (needs docker)"
    task "native:#{platform}" => %w[zsv:check package:modes] do
      # The image's own Ruby, not the host's .ruby-version
      RakeCompilerDock.sh <<~SCRIPT, platform: platform
        export RBENV_VERSION="$(rbenv global)"
        bundle install --local || bundle install
        bundle exec rake native:#{platform} gem
      SCRIPT
    end
  end
end

# Releases are CI-only: merging a lib/zsv/version.rb bump makes release.yml publish and tag.
Rake::Task['release'].clear
desc 'Disabled: releases are published by CI (see RELEASE.md)'
task :release do
  abort 'Releases are published by CI: merge a lib/zsv/version.rb bump (see RELEASE.md).'
end
