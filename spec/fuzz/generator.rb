# frozen_string_literal: true

module ZSVFuzz
  # Turns a seed into a Case: a well-formed document written field by field, in
  # half of the cases then damaged byte by byte, with random options.
  class Generator
    # Characters outside ASCII, by encoding
    ENCODINGS = {
      'UTF-8' => %w[é ß 日本 🎉], 'ISO-8859-1' => %w[é ß], 'Windows-1252' => %w[é €],
      'Shift_JIS' => %w[日 ソ ポ], 'EUC-JP' => %w[日 本], 'ASCII-8BIT' => ["\xFF".b, "\x80\x00".b]
    }.freeze
    SEPARATORS = [',', ',', ',', ';', "\t"].freeze
    # Left out for Shift_JIS, where they can be the second byte of a character: zsv
    # splits on bytes (docs/API_REFERENCE.md § Differences from CSV, "`col_sep`")
    MORE_SEPARATORS = [*SEPARATORS, '|', ' ', ':', 'x'].freeze
    ROW_SEPARATORS = ["\n", "\n", "\r\n", "\r"].freeze
    NAMES = ['a', 'b', 'c', 'id', 'a', '', 'x y'].freeze
    BOM = "\xEF\xBB\xBF".b.freeze

    def initialize(seed)
      @random = Random.new(seed)
      @encoding = chance?(0.7) ? 'UTF-8' : pick(ENCODINGS.keys)
      @col_sep = pick(@encoding == 'Shift_JIS' ? SEPARATORS : MORE_SEPARATORS)
      @row_sep = pick(ROW_SEPARATORS)
      @width = between(1, 6)
    end

    # @return [Case]
    def generate
      damaged = chance?(0.5)
      # Another kind of line ending inside quotes is only unambiguous for CSV
      # when row_sep is given; damage could move it outside the quotes.
      @quoted_line_end = damaged || chance?(0.7) ? @row_sep : pick(ROW_SEPARATORS)
      data = document
      data = damage(data) if damaged
      data = BOM + data if chance?(0.1)
      Case.new(data, options)
    end

    private

    def pick(list) = list[@random.rand(list.size)]
    def chance?(probability) = @random.rand < probability
    def between(min, max) = @random.rand(min..max)

    def document
      @many_rows = chance?(0.03)
      rows = Array.new(@many_rows ? between(50, 300) : between(0, 8)) { row }
      text = rows.join(@row_sep.b)
      chance?(0.6) && !rows.empty? ? text + @row_sep.b : text
    end

    def row
      return ''.b if chance?(0.08)

      width = chance?(0.15) ? between(1, @width + 2) : @width
      Array.new(width) { field }.join(@col_sep.b)
    end

    def field
      text = field_text
      return text unless chance?(0.15) || text.match?(/["\r\n#{Regexp.escape(@col_sep)}]/n)

      %("#{text.gsub('"', '""')}").b
    end

    def field_text
      case @random.rand(20)
      when 0..6 then pick(%w[1 42 3.14 foo bar -7 true]).b
      when 7..9 then ''.b
      when 10, 11 then pick(ENCODINGS.fetch(@encoding)).encode(@encoding).b
      when 12 then pick([' ', ' lead', 'trail ', "'", "nul\0", '\\']).b
      when 13 then (pick(%w[y z]) * long_length).b
      else Array.new(between(1, 4)) { pick(['"', '""', @col_sep, @quoted_line_end, 'q', ' ']) }.join.b
      end
    end

    # Around the sizes where a SIMD block, a read or zsv's smallest buffer ends.
    # Many rows of long fields, read a byte at a time, would take seconds.
    def long_length = pick(@many_rows ? [16, 63, 64, 65] : [15, 16, 17, 31, 63, 64, 65, 200, 4095, 4097])

    def damage(data)
      atoms = data.scan(/\r\n|./mn) # a CRLF stays whole: mixed line endings are a documented difference
      between(1, 4).times do
        position = between(0, atoms.size)
        case @random.rand(4)
        when 0 then atoms.delete_at(position)
        when 1 then atoms.slice!(position..) if chance?(0.3)
        else atoms.insert(position, pick(['"', '"', '"', @col_sep, @row_sep, ' ', "\xFF", "\xC3", 'w']).b)
        end
      end
      atoms.join
    end

    def options
      { encoding: (@encoding unless @encoding == 'UTF-8'), col_sep: (@col_sep unless @col_sep == ','),
        row_sep: (@row_sep if @quoted_line_end != @row_sep || chance?(0.2)), headers: headers,
        columns: columns, **limits }.compact
    end

    def limits
      { skip_lines: [0.15, 1..3], max_row_size: [0.15, 1..120], max_columns: [0.1, 1..6],
        buffer_size: [0.3, 1..80] }.filter_map { |key, (odds, range)| [key, @random.rand(range)] if chance?(odds) }.to_h
    end

    def headers
      @headers ||= case @random.rand(8)
                   when 0..2 then [nil]
                   when 3..5 then [pick([true, true, :first_row])]
                   when 6 then [Array.new(between(0, @width + 1)) { pick(NAMES) }]
                   else [Array.new(between(1, @width + 1)) { pick(NAMES - ['']) }.join(@col_sep)]
                   end
      @headers.first
    end

    def columns
      indexes = Array.new(between(1, 3)) { between(0, @width) }
      return indexes.uniq unless headers

      names = headers.is_a?(String) ? headers.split(@col_sep) : Array(headers)
      names = NAMES.first(4) + %w[1 42 foo bar] unless names.all?(String) && names.any?
      indexes.map { |index| chance?(0.5) ? index : pick(names) }.uniq
    end
  end
end
