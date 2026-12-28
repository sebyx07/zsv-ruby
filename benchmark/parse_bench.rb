# frozen_string_literal: true

# Parsing throughput of ZSV against Ruby's CSV, over the scenarios of benchmark/scenarios.rb.
#
#   bundle exec ruby benchmark/parse_bench.rb
#
# BENCH_TIME / BENCH_WARMUP set the seconds measured per report (default 5 / 2),
# BENCH_JSON=parse.json also writes the numbers to benchmark/results/parse.json.

require_relative 'support'
require_relative 'scenarios'
require 'benchmark/ips'

TIME = Float(ENV.fetch('BENCH_TIME', 5))
WARMUP = Float(ENV.fetch('BENCH_WARMUP', 2))

def measure(scenario)
  path = BenchDatasets.path(scenario.dataset)
  puts "=== #{scenario.name} ==="
  job = Benchmark.ips do |x|
    x.config(time: TIME, warmup: WARMUP)
    { **scenario.csv, 'ZSV' => scenario.zsv }.each { |label, work| x.report(label) { work.call(path) } }
    x.compare!
  end
  job.entries.to_h { |entry| [entry.label, entry.stats.central_tendency] }
end

def compare(scenario)
  speeds = measure(scenario)
  megabytes = BenchDatasets.megabytes(scenario.dataset)
  speeds.map do |label, ips|
    { scenario: scenario.name, parser: label, ips: ips.round(3), mb_per_s: (ips * megabytes).round(1),
      speedup: (ips / speeds.values.first).round(2) }
  end
end

BenchSupport.print_environment
BenchScenarios::ALL.map(&:dataset).uniq.each do |name|
  puts BenchDatasets.describe(name)
  abort "ZSV and CSV disagree on #{name}: the comparison would be meaningless" unless BenchSupport.same_rows?(
    BenchDatasets.path(name)
  )
end
puts

results = BenchScenarios::ALL.flat_map { |scenario| compare(scenario) }

puts '=== Summary ==='
results.each do |result|
  puts format('%-40<scenario>s %-24<parser>s %10.2<ips>f i/s %8.1<mb_per_s>f MB/s %6.2<speedup>fx', result)
end

BenchSupport.write_json('parse', results)
