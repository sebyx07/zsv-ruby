# frozen_string_literal: true

# What the C extension stores and frees, under a GC that runs at every
# allocation and moves objects. Each example runs in a child (run_in_child).
RSpec.describe 'ZSV memory safety', :slow do
  # Every option that puts a VALUE into C memory, and more rows than it takes
  # to start the field cache.
  setup = <<~RUBY
    require 'stringio'
    DATA_ROWS = Array.new(24) { |i| %(\#{i},paid,"a ""q"" \#{i}",\#{'long' * (i % 7)}) }
    CSV_DATA = "id,state,note,text\\n\#{DATA_ROWS.join("\\n")}\\n"
    BROKEN = CSV_DATA + %(1,x"y\\n)
    OPTIONS = [
      {}, { headers: true }, { headers: %w[a b] }, { headers: 'a,b,a,d' }, { columns: [3, 1] },
      { headers: true, columns: ['text', 0] }, { headers: %w[a b c d], columns: ['d'] },
      { liberal_parsing: false }, { liberal_parsing: false, headers: true, columns: ['note'] }
    ].freeze

    def rows_then_error(parser)
      rows = []
      parser.each { |row| rows << row; yield if block_given? }
      [rows, nil]
    rescue ZSV::Error => e
      [rows, e.message]
    end

    def check(expected, actual)
      GC.stress = false
      abort "expected \#{expected.inspect}\\ngot \#{actual.inspect}" unless expected == actual
    end
  RUBY

  it 'returns the same rows and errors when every allocation runs the GC' do
    run_in_child(<<~RUBY)
      #{setup}
      OPTIONS.product([CSV_DATA, BROKEN]).each do |options, data|
        run = -> { [rows_then_error(ZSV::Parser.from_string(data, **options)),
                    rows_then_error(ZSV.new(StringIO.new(data), buffer_size: 100, **options))] }
        expected = run.call
        GC.stress = true
        check(expected, run.call)
      end
    RUBY
  end

  it 'returns the same rows and errors when objects move between two rows' do
    run_in_child(<<~RUBY)
      #{setup}
      exit unless GC.respond_to?(:verify_compaction_references)

      OPTIONS.each do |options|
        expected = rows_then_error(ZSV::Parser.from_string(BROKEN, **options))
        parser = ZSV::Parser.from_string(BROKEN, **options)
        actual = rows_then_error(parser) { GC.verify_compaction_references(expand_heap: true, toward: :empty) }
        check(expected, actual)
      rescue NotImplementedError # no compaction on this platform
        exit
      end
    RUBY
  end

  it 'returns the same rows when objects move while a row is built' do
    run_in_child(<<~RUBY)
      #{setup}
      begin
        GC.auto_compact = true
      rescue NotImplementedError
        exit
      end

      OPTIONS.each do |options|
        expected = rows_then_error(ZSV::Parser.from_string(BROKEN, **options))
        GC.stress = true
        check(expected, rows_then_error(ZSV::Parser.from_string(BROKEN, **options)))
      end
    RUBY
  end

  it 'survives every way to stop early' do
    run_in_child(<<~RUBY)
      #{setup}
      failing = Object.new
      failing.define_singleton_method(:read) do |size|
        @reads = @reads.to_i + 1
        @reads > 2 ? raise(IOError, 'gone') : (CSV_DATA * 9)[0, size]
      end
      GC.stress = true

      ZSV.new(CSV_DATA).tap(&:close).close
      ZSV.new(CSV_DATA).tap { |parser| parser.each { parser.close } }
      ZSV.new(CSV_DATA, headers: true).each { break }
      begin
        ZSV.new(CSV_DATA).each { raise 'stop' }
      rescue RuntimeError
        nil
      end
      begin
        ZSV.new(failing, buffer_size: 500).read
        abort 'the error of #read was lost'
      rescue IOError
        nil
      end
      [[], [%w[id]]].each do |arguments|
        parser = ZSV.new(CSV_DATA, headers: arguments.first || true)
        first = parser.shift
        parser.rewind
        abort 'rewind changed the rows' unless parser.shift == first
        parser.close
      end
      5.times { ZSV.new(BROKEN, liberal_parsing: false, headers: true).shift }
      ZSV.new(BROKEN, liberal_parsing: false).tap { |parser| 25.times { parser.shift } } # error pending
      GC.start
    RUBY
  end

  it 'refuses to be used from its own source' do
    run_in_child(<<~RUBY)
      %i[shift read close rewind].each do |operation|
        io = Object.new
        parser = nil
        io.define_singleton_method(:read) { |_size| parser.public_send(operation) }
        parser = ZSV.new(io)
        begin
          parser.shift
          abort "\#{operation} was allowed"
        rescue ZSV::Error => e
          abort e.message unless e.message.include?('in use')
        end
      end
    RUBY
  end
end
