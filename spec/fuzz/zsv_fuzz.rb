# frozen_string_literal: true

require 'csv'
require 'stringio'
require 'tempfile'
require 'zsv'

# Differential fuzzer: random CSV and random options, with Ruby's CSV as the
# oracle (spec/CLAUDE.md § Fuzzer). Case number N is generated from seed + N, so
# one seed replays one case.
#
#   bin/fuzz                                              random seed, time-boxed
#   ZSVFuzz.check!("a,b\n1,2\n", headers: true)           every property, one input
module ZSVFuzz
  # One input. +options+ are ZSV options: +encoding+ is the encoding of +data+,
  # +columns+ is read by the projection property only.
  Case = Data.define(:data, :options) do
    def encoding = Encoding.find(options.fetch(:encoding, 'UTF-8'))
    def string = data.dup.force_encoding(encoding)
    def parser_options = options.except(:encoding, :columns)

    # A shell command that checks this input alone
    def to_command
      arguments = [data.b.dump, *options.map { |key, value| "#{key}: #{value.inspect}" }].join(', ')
      "ruby -Ilib -Ispec/fuzz -rzsv_fuzz -e '#{"ZSVFuzz.check!(#{arguments})".gsub("'", %q('\\\''))}'"
    end
  end

  # What a caller sees: the rows, #headers after them, and the error that ended them.
  Outcome = Data.define(:rows, :headers, :error) do
    def strings = rows.flat_map { |row| row.is_a?(Hash) ? row.values : row }.compact
  end

  # An error. +type+ is the class name without its namespace, which CSV and ZSV share.
  Failure = Data.define(:type, :line, :message) do
    def self.of(error)
      new(error.class.name[/\w+\z/], (error.line_number if error.respond_to?(:line_number)), error.message)
    end

    def self.over_limit(line) = new('MalformedCSVError', line, 'a row over max_row_size or max_columns')
    def malformed? = self != self.class.over_limit(line)
  end

  Mismatch = Data.define(:property, :subject, :expected, :actual)

  class Divergence < StandardError
    def initialize(kase, mismatch)
      super(<<~TEXT)
        #{mismatch.property}: #{mismatch.subject}
          expected #{mismatch.expected.inspect}
          actual   #{mismatch.actual.inspect}
          #{kase.to_command}
      TEXT
    end
  end
end

require_relative 'generator'
require_relative 'malformed_record'
require_relative 'oracle'
require_relative 'projection'
require_relative 'properties'
require_relative 'shrinker'
require_relative 'sources'

module ZSVFuzz
  module_function

  # @raise [Divergence] when a property does not hold for this input
  def check!(data, **options)
    kase = Case.new(data.b, options)
    mismatch = Properties.check(kase)
    raise Divergence.new(kase, mismatch) if mismatch
  end

  # Checks the cases of +seed+, +seed+ + 1, ... and raises on the first
  # divergence, shrunk. Yields each case's seed before running it.
  #
  # @param seeds [Enumerable<Integer>]
  # @param properties [Array<Symbol>] names in Properties::ALL
  # @raise [Divergence]
  def run(seeds, properties: Properties::ALL)
    seeds.each do |seed|
      yield seed if block_given?
      kase = Generator.new(seed).generate
      mismatch = Properties.check(kase, properties)
      next unless mismatch

      raise Divergence.new(*Shrinker.shrink(kase, mismatch))
    end
  end
end
