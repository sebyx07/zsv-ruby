# frozen_string_literal: true

module ZSVFuzz
  # What must hold for every input. Each property returns nil or a Mismatch.
  module Properties
    ALL = %i[matches_csv strict_matches_csv sources_agree columns_project rewind_replays].freeze

    module_function

    # @return [Mismatch, nil] the first property that does not hold
    def check(kase, properties = ALL)
      properties.each do |property|
        mismatch = public_send(property, kase)
        return mismatch if mismatch
      end
      nil
    end

    # Input CSV accepts gives CSV's rows
    def matches_csv(kase)
      expected = Oracle.expected(kase)
      return if expected.nil? || expected.error&.malformed?

      actual = Sources.string(kase)
      Mismatch.new(:matches_csv, 'ZSV against CSV', expected, actual) unless same?(expected, actual)
    end

    # Strict mode rejects what CSV rejects: same rows, then same error, same line
    def strict_matches_csv(kase)
      expected = Oracle.expected(kase) or return
      actual = Sources.string(kase, liberal_parsing: false)
      return if same?(expected, actual, either_type: !kase.string.valid_encoding?)

      Mismatch.new(:strict_matches_csv, 'liberal_parsing: false against CSV', expected, actual)
    end

    # The rows depend neither on where the bytes come from nor on how many at a time
    def sources_agree(kase)
      [{}, { liberal_parsing: false }].each do |mode|
        reference = Sources.string(kase, **mode)
        return unlabelled(kase, reference) unless labelled?(kase, reference)

        Sources.each(kase, mode) do |subject, actual|
          expected = actual.headers == Sources::NO_HEADERS ? reference.with(headers: actual.headers) : reference
          next if actual == expected || over_limit_first?(kase, expected, actual)

          return Mismatch.new(:sources_agree, "#{subject} #{mode}", expected, actual)
        end
      end
      nil
    end

    # +columns:+ gives what picking the same fields from the full rows gives
    def columns_project(kase)
      columns = kase.options[:columns] or return
      expected = Projection.new(kase, columns).expected or return
      actual = Sources.string(kase, columns: columns)

      Mismatch.new(:columns_project, "columns: #{columns}", expected, actual) unless same?(expected, actual)
    end

    # #rewind starts over, from the middle of the rows and from the end
    def rewind_replays(kase)
      expected = Sources.string(kase)
      return if expected.error

      parser = ZSV::Parser.from_string(kase.string, **kase.parser_options)
      (kase.data.bytesize % 4).times { parser.shift }
      2.times do
        parser.rewind
        actual = Sources.drain(parser)
        return Mismatch.new(:rewind_replays, 'rows after #rewind', expected, actual) unless actual == expected
      end
      nil
    ensure
      parser&.close
    end

    # A record that is over a limit and malformed reports what is met first: the
    # malformed part may be further on than the parser is allowed to hold
    def over_limit_first?(kase, expected, actual)
      kase.options.keys.intersect?(%i[max_row_size max_columns]) && expected.error && actual.error &&
        same?(expected, actual, either_type: true)
    end

    # Fields are frozen and in the source's encoding
    def labelled?(kase, outcome)
      outcome.strings.all? { |string| string.frozen? && string.encoding == kase.encoding }
    end

    def unlabelled(kase, outcome)
      Mismatch.new(:sources_agree, 'frozen fields in the source encoding', kase.encoding, outcome)
    end

    # Messages are not compared: CSV has no limits, so no words for them. With
    # +either_type+ a record holding a quoting error and an invalid byte may
    # report either one.
    def same?(expected, actual, either_type: false)
      return false unless expected.rows == actual.rows && expected.headers == actual.headers

      wanted = expected.error
      got = actual.error
      return wanted == got if wanted.nil? || got.nil?

      wanted.line == got.line && (either_type || wanted.type == got.type)
    end
  end
end
