# frozen_string_literal: true

require 'fileutils'

# Fixed, reproducible CSV files for the benchmarks. Generated from a fixed seed into tmp/benchmark
# (override with BENCH_DATA_DIR), so two runs, and two machines, parse identical bytes.
#
# Needs neither Bundler nor a CSV parser: bin/bench loads it next to another commit's ZSV.
module BenchDatasets
  DATA_DIR = ENV.fetch('BENCH_DATA_DIR', File.expand_path('../tmp/benchmark', __dir__))
  SEED = 20_240_101
  WORDS = %w[alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima].freeze
  STATUSES = %w[active inactive pending].freeze

  # name => [rows, columns, kind of field]
  DATASETS = {
    small: [1_000, 5, :mixed],
    plain: [100_000, 10, :mixed],
    wide: [10_000, 100, :mixed],
    quoted: [50_000, 8, :quoted],
    categories: [100_000, 10, :category],
    records: [50_000, 20, :mixed]
  }.freeze

  module_function

  # @param name [Symbol] a key of DATASETS
  # @return [String] path of the dataset, generated on first use
  def path(name)
    rows, columns, kind = DATASETS.fetch(name)
    path = File.join(DATA_DIR, "#{name}-#{rows}x#{columns}-seed#{SEED}.csv")
    return path if File.exist?(path)

    FileUtils.mkdir_p(DATA_DIR)
    File.write("#{path}.part", generate(rows, columns, kind))
    File.rename("#{path}.part", path)
    path
  end

  def generate(rows, columns, kind)
    random = Random.new(SEED)
    lines = [Array.new(columns) { |column| "col#{column + 1}" }.join(',')]
    rows.times do |row|
      lines << Array.new(columns) { |column| field(random, row, column, kind) }.join(',')
    end
    "#{lines.join("\n")}\n"
  end

  # Mixed fields are integers, decimals and words. Quoted datasets add, in every third column, a
  # separator, an escaped quote or a line break. Category datasets repeat a few values in every
  # column but the first, as exports full of statuses, countries and flags do.
  def field(random, row, column, kind)
    return quoted_field(random, row) if kind == :quoted && (column % 3).zero?
    return category_field(random, column) if kind == :category && column.positive?

    mixed_field(random, row, column)
  end

  def mixed_field(random, row, column)
    case column % 4
    when 0 then row.to_s
    when 1 then "#{WORDS[random.rand(WORDS.size)]}_#{row}"
    when 2 then format('%.2f', random.rand * 10_000)
    else WORDS[random.rand(WORDS.size)]
    end
  end

  def quoted_field(random, row)
    word = WORDS[random.rand(WORDS.size)]
    case random.rand(3)
    when 0 then %("#{word}, #{row}")
    when 1 then %("say ""#{word}""")
    else %("#{word}\n#{row}")
    end
  end

  def category_field(random, column)
    case column % 3
    when 0 then random.rand(20).to_s
    when 1 then STATUSES[random.rand(STATUSES.size)]
    else WORDS[random.rand(WORDS.size)]
    end
  end

  def megabytes(name)
    File.size(path(name)) / 1024.0 / 1024.0
  end

  def describe(name)
    rows, columns, kind = DATASETS.fetch(name)
    format('%<name>s: %<rows>d rows x %<columns>d cols of %<kind>s fields, %<mb>.1f MB',
           name: name, rows: rows, columns: columns, kind: kind, mb: megabytes(name))
  end
end
