# frozen_string_literal: true

require 'bundler/setup'
require 'csv'
require 'fileutils'
require 'json'
require 'zsv'
require_relative 'datasets'

# Shared by the benchmarks against CSV: the check that both parsers do the same work, and the
# report of the environment the numbers were taken in.
module BenchSupport
  RESULTS_DIR = File.expand_path('results', __dir__)

  module_function

  # Rows of both parsers in ZSV's shape, to prove they do the same work.
  def same_rows?(path)
    ZSV.read(path) == CSV.read(path, nil_value: '')
  end

  def environment
    {
      ruby: RUBY_DESCRIPTION,
      yjit: defined?(RubyVM::YJIT) ? RubyVM::YJIT.enabled? : false,
      platform: RUBY_PLATFORM,
      zsv_gem: ZSV::VERSION,
      csv_gem: CSV::VERSION,
      cpu: cpu_model
    }
  end

  def cpu_model
    return `sysctl -n machdep.cpu.brand_string`.strip if RUBY_PLATFORM.include?('darwin')

    File.foreach('/proc/cpuinfo') { |line| return line.split(':', 2).last.strip if line.start_with?('model name') }
    'unknown'
  rescue SystemCallError
    'unknown'
  end

  def print_environment
    puts 'Environment'
    environment.each { |key, value| puts "  #{key.to_s.ljust(9)} #{value}" }
    puts
  end

  # Writes the results as JSON when BENCH_JSON names a file (relative names
  # go to benchmark/results/), for tooling that tracks them.
  def write_json(benchmark, results)
    target = ENV.fetch('BENCH_JSON', nil)
    return unless target

    path = File.expand_path(target, RESULTS_DIR)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.pretty_generate(benchmark: benchmark, environment: environment, results: results))
    puts "Results written to #{path}"
  end
end
