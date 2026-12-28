# frozen_string_literal: true

require 'optparse'
require_relative 'zsv_fuzz'

# The command behind bin/fuzz, which documents the options.
module ZSVFuzz
  module CLI
    DEFAULT_SECONDS = 10

    module_function

    def main(argv)
      $stdout.sync = true # a crash must not take the seed with it
      options = parse(argv)
      seed = options.fetch(:seed) { Random.new_seed % (2**32) }
      puts "seed #{seed}"
      started = now
      cases = run_until(seed, options[:iterations], started + options.fetch(:seconds, DEFAULT_SECONDS))
      puts format('%<cases>d cases in %<seconds>.1f s, no divergence', cases: cases, seconds: now - started)
    end

    def parse(argv)
      options = {}
      OptionParser.new do |parser|
        parser.on('--seconds N', Float) { |value| options[:seconds] = positive(value) }
        parser.on('--seed S', Integer) { |value| options[:seed] = value }
        parser.on('--iterations N', Integer) { |value| options[:iterations] = positive(value) }
      end.parse!(argv)
      raise OptionParser::InvalidArgument, argv.join(' ') if argv.any?

      options
    rescue OptionParser::ParseError => e
      warn "bin/fuzz: #{e.message}"
      exit 2
    end

    def positive(value)
      return value if value.positive?

      raise OptionParser::InvalidArgument, "#{value} (must be more than 0)"
    end

    # --iterations runs exactly that many cases; otherwise the clock decides, after
    # the first: a run that checked nothing must not pass
    def run_until(seed, iterations, deadline)
      cases = 0
      current = seed
      ZSVFuzz.run(iterations ? (seed...(seed + iterations)) : (seed..)) do |case_seed|
        return cases if iterations.nil? && cases.positive? && now > deadline

        record_progress(current = case_seed)
        cases += 1
      end
      cases
    rescue Divergence => e
      puts "\n#{e.message}\nreplay the unshrunk case: bin/fuzz --seed #{current} --iterations 1"
      exit 1
    end

    # A crash takes the process with it: bin/fuzz reads the seed from this file
    def record_progress(seed)
      @progress ||= File.open(ENV.fetch('ZSV_FUZZ_PROGRESS', File::NULL), 'w')
      @progress.pwrite("#{seed}\n", 0)
    end

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end

ZSVFuzz::CLI.main(ARGV)
