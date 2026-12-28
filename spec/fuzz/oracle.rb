# frozen_string_literal: true

module ZSVFuzz
  # CSV's answer for a Case, brought to the shape docs/API_REFERENCE.md
  # § Differences from CSV documents. Each adjustment names its row there.
  class Oracle
    # What CSV says to a line ending other than row_sep outside quotes. ZSV ends
    # the row there ("Mixed line endings in one input", "`row_sep`").
    OTHER_LINE_ENDING = /Unquoted fields do not allow new line/
    Record = Data.define(:fields, :line)

    # @return [Outcome, nil] what ZSV must answer with +liberal_parsing: false+,
    #   nil when the input is outside what the two parsers agree to compare
    def self.expected(kase) = new(kase).expected

    def initialize(kase)
      @options = kase.options
      # "UTF-8 BOM": always dropped
      @data = kase.data.b.delete_prefix(Generator::BOM).force_encoding(kase.encoding)
      @csv_options = { col_sep: @options.fetch(:col_sep, ','), row_sep: row_sep,
                       nil_value: '' } # "Empty unquoted field"
    end

    def expected
      return unless @csv_options[:row_sep]

      records, error = read_records
      return if error&.message&.match?(OTHER_LINE_ENDING)

      # "Row limits": CSV has none, so the first record over one is found here
      over = records.index { |record| over_limit?(record) }
      if over
        error = Failure.over_limit(over + 1)
        records = records.first(over)
      end
      rows, headers = shape(records.drop(@options.fetch(:skip_lines, 0))) # "`skip_lines`"
      Outcome.new(rows, headers, error)
    end

    private

    # nil when the input mixes line endings and the caller did not choose one
    def row_sep
      given = @options[:row_sep]
      return given if given.is_a?(String)

      kinds = @data.b.scan(/\r\n|\n|\r/n).uniq
      kinds.first || "\n" if kinds.size <= 1
    end

    # Every record before the malformed one, and the error
    def read_records
      records, error = read(@data)
      return [records, error] unless error&.type == 'InvalidEncodingError' && records.size < error.line - 1

      read_before_invalid_byte(error)
    end

    # csv before 3.4.0 checks a whole String first: it gives no row before an invalid byte and
    # counts physical lines. The rows and the number come from the same bytes in BINARY instead.
    def read_before_invalid_byte(error)
      records, earlier = read(@data.b)
      valid = records.map { |record| label(record) }.take_while { |record| record.line.valid_encoding? }
      return [valid, earlier] if earlier && valid.size == records.size

      line = valid.size + 1
      [valid, error.with(line: line, message: error.message.sub(/line \d+/, "line #{line}"))]
    end

    def read(data)
      csv = CSV.new(data, **@csv_options)
      records = []
      while (fields = csv.shift)
        records << Record.new(fields, csv.line)
      end
      [records, nil]
    rescue CSV::MalformedCSVError => e
      [records, Failure.of(e)]
    end

    def label(record)
      strings = [record.line, *record.fields].map { |string| string.dup.force_encoding(@data.encoding) }
      Record.new(strings.drop(1), strings.first)
    end

    def over_limit?(record)
      record.line.b.chomp(@csv_options[:row_sep].b).bytesize > @options.fetch(:max_row_size, 262_144) ||
        record.fields.size > @options.fetch(:max_columns, 1024)
    end

    def shape(records)
      return [records.map(&:fields), nil] unless @options[:headers]

      csv = CSV.new(from_header_row(records).map(&:line).join, headers: @options[:headers], **@csv_options)
      rows = csv.each.to_a
      names = csv.headers
      return [[], nil] unless names.is_a?(Array) # "`#headers` before the first read"

      [rows.map { |row| hash_row(row, names.size) }, names]
    end

    # "Blank lines before the header row", when the data has one
    def from_header_row(records)
      return records unless [true, :first_row].include?(@options[:headers])

      records.drop_while { |record| record.fields.empty? }
    end

    # "Row and table classes", "Fields beyond the header row"
    def hash_row(csv_row, width)
      csv_row.each_with_index.with_object({}) do |((header, field), index), row|
        key = index < width ? header : index
        row[key] = field unless row.key?(key)
      end
    end
  end
end
