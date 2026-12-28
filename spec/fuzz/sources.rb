# frozen_string_literal: true

module ZSVFuzz
  # Every way to hand a Case to ZSV, each run to its end or its error.
  module Sources
    BUFFER_SIZES = [1, 3, 64, 5000].freeze
    NO_HEADERS = 'an Enumerator has none'

    # An IO that returns fewer bytes than asked for, as a socket wrapper may, and
    # that can only be read in pieces
    class ShortReads
      def initialize(data)
        @io = StringIO.new(data.b)
        @random = Random.new(data.bytesize)
      end

      def read(length) = @io.read(@random.rand(1..[length, 9].min))
    end

    module_function

    # The reference the other sources are compared with
    def string(kase, **)
      outcome { ZSV::Parser.from_string(kase.string, **kase.parser_options, **) }
    end

    # Yields the name and the Outcome of every other source
    def each(kase, mode, &)
      options = kase.parser_options.merge(mode)
      # Only with a line ending is the String data for certain, not a path
      yield 'ZSV.parse_enum', outcome { ZSV.parse_enum(kase.string, **options) } if kase.data.match?(/[\r\n]/n)
      each_buffer_size(kase, options, &)
      # A String and a StringIO know their encoding, these have to be told
      options = options.merge(encoding: kase.encoding) if kase.options.key?(:encoding)
      yield 'IO with short reads', outcome { ZSV::Parser.new(ShortReads.new(kase.data), **options) }
      each_file(kase, options, &)
    end

    def each_buffer_size(kase, options)
      BUFFER_SIZES.each do |size|
        sized = options.merge(buffer_size: size)
        yield "String, buffer_size: #{size}", outcome { ZSV::Parser.from_string(kase.string, **sized) }
        yield "StringIO, buffer_size: #{size}", outcome { ZSV::Parser.new(StringIO.new(kase.string), **sized) }
      end
    end

    def each_file(kase, options)
      Tempfile.create('zsv-fuzz') do |file|
        file.binmode.write(kase.data)
        file.flush
        yield 'ZSV.open', outcome { ZSV.open(file.path, **options) }
        yield 'ZSV.foreach', outcome { ZSV.foreach(file.path, **options) }
        yield 'ZSV.open, buffer_size: 2', outcome { ZSV.open(file.path, **options, buffer_size: 2) }
      end
    end

    # @yieldreturn [ZSV::Parser, Enumerator] opened here so that its errors count too
    def outcome
      source = yield
      drain(source)
    rescue StandardError => e
      Outcome.new([], nil, Failure.of(e))
    ensure
      source.close if source.respond_to?(:close)
    end

    def drain(source)
      rows = []
      error = nil
      begin
        source.each { |row| rows << row }
      rescue StandardError => e
        error = Failure.of(e)
      end
      Outcome.new(rows, source.respond_to?(:headers) ? source.headers : NO_HEADERS, error)
    end
  end
end
