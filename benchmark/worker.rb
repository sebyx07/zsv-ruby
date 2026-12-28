# frozen_string_literal: true

# One side of bin/bench: a process with one build of ZSV loaded (`ruby -I <its lib> worker.rb`).
# Reads the index of a scenario per line, runs it once and answers with one line of JSON: the
# measurement, or null when this build lacks what the scenario needs. An error kills the process,
# which fails the run.

require 'json'
require 'zsv'
require_relative 'scenarios'

def measure(scenario)
  return unless scenario.needs.call

  path = BenchDatasets.path(scenario.dataset)
  GC.start
  allocated = GC.stat(:total_allocated_objects)
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  scenario.zsv.call(path)
  seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  { seconds: seconds, allocations: GC.stat(:total_allocated_objects) - allocated }
end

$stdout.sync = true
$stdin.each_line { |line| puts JSON.generate(measure(BenchScenarios::ALL.fetch(Integer(line)))) }
