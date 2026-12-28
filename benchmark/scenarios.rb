# frozen_string_literal: true

require_relative 'datasets'

# What the benchmarks measure: benchmark/parse_bench.rb runs every scenario against Ruby's CSV,
# bin/bench runs the ZSV side of each against another commit.
#
# Both parsers do the same work in each scenario: every row is yielded to a block and dropped, or
# collected. ZSV returns "" where CSV returns nil and its strings are frozen; with headers ZSV
# builds a Hash per row and CSV a CSV::Row, so the Hash that CSV::Row#to_h builds is there as well.
module BenchScenarios
  # zsv: and each value of csv: take the dataset's path. needs: tells whether the loaded ZSV has
  # what the scenario uses, for a commit older than it. bytes: is the input parsed, given the path.
  Scenario = Data.define(:name, :dataset, :zsv, :csv, :needs, :bytes) do
    def initialize(needs: -> { true }, bytes: ->(path) { File.size(path) }, **)
      super
    end

    def megabytes
      bytes.call(BenchDatasets.path(dataset)) / 1024.0 / 1024.0
    end
  end

  LINES = 1_000
  PICKED = [0, 49, 99].freeze

  # The first LINES lines of the small dataset, for the scenarios that parse a line at a time
  def self.lines(path)
    (@lines ||= {})[path] ||= File.foreach(path).first(LINES)
  end

  def self.option?(name)
    defined?(ZSV::Options::KNOWN_KEYS) && ZSV::Options::KNOWN_KEYS.include?(name)
  end

  def self.string(path)
    (@strings ||= {})[path] ||= File.read(path)
  end

  def self.foreach(dataset)
    Scenario.new(name: "foreach, #{dataset}", dataset: dataset,
                 zsv: ->(path) { ZSV.foreach(path) { |row| row } },
                 csv: { 'CSV.foreach' => ->(path) { CSV.foreach(path) { |row| row } } })
  end

  def self.foreach_headers(dataset)
    Scenario.new(name: "foreach headers: true, #{dataset}", dataset: dataset,
                 zsv: ->(path) { ZSV.foreach(path, headers: true) { |row| row } },
                 csv: {
                   'CSV.foreach (CSV::Row)' => ->(path) { CSV.foreach(path, headers: true) { |row| row } },
                   'CSV.foreach (to_h)' => ->(path) { CSV.foreach(path, headers: true, &:to_h) }
                 })
  end

  ALL = [
    foreach(:small),
    foreach(:plain),
    foreach(:wide),
    foreach(:quoted),
    foreach(:categories),
    foreach_headers(:plain),
    foreach_headers(:records),
    Scenario.new(name: "columns: #{PICKED.size} of 100, wide", dataset: :wide,
                 needs: -> { option?(:columns) },
                 zsv: ->(path) { ZSV.foreach(path, columns: PICKED) { |row| row } },
                 csv: { 'CSV.foreach (values_at)' => lambda { |path|
                   CSV.foreach(path) { |row| row.values_at(*PICKED) }
                 } }),
    Scenario.new(name: 'parse a String into rows, plain', dataset: :plain,
                 zsv: ->(path) { ZSV.parse(string(path)) },
                 csv: { 'CSV.parse' => ->(path) { CSV.parse(string(path)) } }),
    Scenario.new(name: "parse_line, #{LINES} lines", dataset: :small,
                 needs: -> { ZSV.respond_to?(:parse_line) },
                 bytes: ->(path) { lines(path).sum(&:bytesize) },
                 zsv: ->(path) { lines(path).each { |line| ZSV.parse_line(line) } },
                 csv: { 'CSV.parse_line' => ->(path) { lines(path).each { |line| CSV.parse_line(line) } } }),
    Scenario.new(name: 'strict (liberal_parsing: false), quoted', dataset: :quoted,
                 needs: -> { option?(:liberal_parsing) },
                 zsv: ->(path) { ZSV.foreach(path, liberal_parsing: false) { |row| row } },
                 csv: { 'CSV.foreach' => ->(path) { CSV.foreach(path) { |row| row } } })
  ].freeze
end
