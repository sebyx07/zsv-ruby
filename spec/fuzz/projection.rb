# frozen_string_literal: true

module ZSVFuzz
  # The Outcome +columns:+ must give, computed from the rows ZSV returns without
  # it (and without +headers:+, so that every field of a row is there to pick).
  class Projection
    def initialize(kase, columns)
      @kase = kase
      @columns = columns
    end

    # @return [Outcome, nil] nil when two different columns share a selected header
    def expected
      full = Sources.string(@kase, headers: nil)
      return arrays(full) unless @kase.options[:headers]

      names = given_names
      rows = names ? full.rows : full.rows.drop_while(&:empty?) # as without +columns:+
      names ||= rows.shift
      return full.with(rows: []) unless names

      hashes(full.with(rows: rows), names)
    end

    private

    def given_names
      case (headers = @kase.options[:headers])
      when Array then headers
      when String then CSV.parse_line(headers, col_sep: @kase.options.fetch(:col_sep, ','), nil_value: '')
      end
    end

    def arrays(full)
      return rejected unless @columns.all?(Integer)

      full.with(rows: full.rows.map { |row| row.empty? ? [] : @columns.map { |index| row[index] } })
    end

    def hashes(full, names)
      indexes = @columns.map { |column| index_of(column, names) }.uniq
      return missing(names) if indexes.any? { |index| index >= names.size }

      headers = names.values_at(*indexes)
      return if headers.uniq != headers

      full.with(rows: full.rows.map { |row| headers.zip(row.values_at(*indexes)).to_h }, headers: names)
    end

    def index_of(column, names) = column.is_a?(Integer) ? column : names.index(column) || names.size

    # Known before parsing when the caller gave the headers, else at the header row
    def missing(names)
      given_names ? rejected : Outcome.new([], names, Failure.new('Error', nil, 'missing column'))
    end

    def rejected = Outcome.new([], nil, Failure.new('ArgumentError', nil, 'missing column'))
  end
end
