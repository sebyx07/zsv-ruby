# frozen_string_literal: true

# ZSV of this checkout against ZSV of another commit. Run through bin/bench, which documents it.
#
# Both sides run the scenarios of this checkout, in processes of their own, taking turns run by
# run, so a busy machine slows both. The best time of each side is compared: noise only adds time.

require 'etc'
require 'fileutils'
require 'json'
require 'open3'
require 'optparse'
require 'rbconfig'
require_relative 'scenarios'

module BenchCompare
  ROOT = File.expand_path('..', __dir__)
  MIN_RUNS = 3

  # A commit's ZSV, built once under tmp/bench/ from `git archive`.
  class Base
    attr_reader :sha, :title

    # @param ref [String, nil] nil for the merge base with origin/main
    def initialize(ref)
      ref ||= git('merge-base', 'HEAD', 'origin/main')
      @sha = git('rev-parse', '--verify', "#{ref}^{commit}")
      @title = git('log', '-1', '--format=%h %s', @sha)
      @dir = File.join(ROOT, 'tmp', 'bench', "#{@sha}-#{RUBY_VERSION}-#{RUBY_PLATFORM}")
    end

    def lib
      build unless File.exist?(@dir)
      File.join(@dir, 'lib')
    end

    private

    def git(*)
      output, status = Open3.capture2('git', *, chdir: ROOT)
      status.success? ? output.strip : abort('bin/bench: git failed, see above')
    end

    # Built beside its final place, so an interrupted build is never taken for a finished one
    def build
      partial = "#{@dir}.part"
      FileUtils.rm_rf(partial)
      FileUtils.mkdir_p(File.join(partial, 'build'))
      warn "Building ZSV of #{@title}"
      Open3.pipeline(['git', 'archive', @sha, { chdir: ROOT }], ['tar', '-x', '-C', partial]).all?(&:success?) or
        abort('bin/bench: could not extract the base commit')
      [[RbConfig.ruby, '../ext/zsv/extconf.rb'], ['make']].each do |command|
        output, status = Open3.capture2e(*command, chdir: File.join(partial, 'build'))
        abort "#{output}\nbin/bench: building the base commit failed" unless status.success?
      end
      extension = "zsv.#{RbConfig::CONFIG.fetch('DLEXT')}"
      FileUtils.cp(File.join(partial, 'build', extension), File.join(partial, 'lib', 'zsv', extension))
      File.rename(partial, @dir)
    end
  end

  # A process holding one build of ZSV
  class Side
    def initialize(lib)
      @io = IO.popen([RbConfig.ruby, '-I', lib, File.join(__dir__, 'worker.rb')], 'r+')
    end

    def run(index)
      @io.puts(index)
      answer = @io.gets or abort "bin/bench: #{BenchScenarios::ALL[index].name} failed, see above"
      JSON.parse(answer, symbolize_names: true)
    end

    def close
      @io.close
    end
  end

  module_function

  # @return [Hash] best seconds and allocations of each side, without base when it lacks the feature
  def compare(index, base_lib, seconds)
    sides = { base: Side.new(base_lib), tree: Side.new(File.join(ROOT, 'lib')) }
    warm = sides.transform_values { |side| side.run(index) }
    abort "bin/bench: this checkout does not support #{BenchScenarios::ALL[index].name}" unless warm[:tree]

    sides.delete(:base).close unless warm[:base]
    best_of(take_turns(sides, index, seconds))
  ensure
    sides.each_value(&:close)
  end

  def take_turns(sides, index, seconds)
    runs = sides.transform_values { [] }
    order = sides.keys
    until runs.values.all? { |taken| taken.size >= MIN_RUNS && taken.sum { |run| run[:seconds] } >= seconds }
      order.each { |name| runs[name] << sides[name].run(index) }
      order.reverse!
    end
    runs
  end

  def best_of(runs)
    runs.transform_values do |taken|
      { seconds: taken.map { |run| run[:seconds] }.min, allocations: taken.map { |run| run[:allocations] }.min }
    end
  end

  def row(result)
    base, tree = result.values_at(:base, :tree)
    [result[:scenario],
     base ? milliseconds(base) : 'n/a', milliseconds(tree),
     base ? format('%.2fx', base[:seconds] / tree[:seconds]) : 'n/a',
     base ? base[:allocations].to_s : 'n/a', tree[:allocations].to_s]
  end

  def milliseconds(side)
    format('%.2f', side[:seconds] * 1000)
  end

  HEADINGS = ['scenario', 'base ms', 'tree ms', 'speedup', 'base allocations', 'tree allocations'].freeze

  def text_table(rows)
    widths = [HEADINGS, *rows].transpose.map { |column| column.map(&:size).max }
    [HEADINGS, *rows].map do |cells|
      cells.each_with_index.map { |cell, i| i.zero? ? cell.ljust(widths[i]) : cell.rjust(widths[i]) }.join('  ')
    end
  end

  def markdown_table(rows)
    [HEADINGS, ['---', *['---:'] * (HEADINGS.size - 1)], *rows].map { |cells| "| #{cells.join(' | ')} |" }
  end

  def options(argv)
    options = { seconds: 2.0, only: //, markdown: false }
    OptionParser.new do |parser|
      parser.on('--time SECONDS', Float) { |seconds| options[:seconds] = seconds }
      parser.on('--only REGEXP', Regexp) { |regexp| options[:only] = regexp }
      parser.on('--markdown') { options[:markdown] = true }
      parser.on('--json PATH') { |path| options[:json] = path }
    end.parse!(argv)
    options[:ref] = argv.shift
    abort "bin/bench: unexpected argument #{argv.first}" if argv.any?
    options
  end

  def main(argv)
    options = options(argv)
    base = Base.new(options[:ref])
    base_lib = base.lib
    indexes = BenchScenarios::ALL.each_index.select { |i| BenchScenarios::ALL[i].name.match?(options[:only]) }
    abort 'bin/bench: --only matches no scenario' if indexes.empty?

    results = indexes.map do |index|
      warn "Running #{BenchScenarios::ALL[index].name}"
      { scenario: BenchScenarios::ALL[index].name, **compare(index, base_lib, options[:seconds]) }
    end
    report(results, base, options)
  end

  def report(results, base, options)
    rows = results.map { |result| row(result) }
    puts "base: #{base.title}", "tree: this checkout, #{RUBY_DESCRIPTION}, #{Etc.nprocessors} CPUs", ''
    puts options[:markdown] ? markdown_table(rows) : text_table(rows)
    return unless options[:json]

    File.write(options[:json], JSON.pretty_generate(base: base.sha, ruby: RUBY_DESCRIPTION, results: results))
  end
end

BenchCompare.main(ARGV)
