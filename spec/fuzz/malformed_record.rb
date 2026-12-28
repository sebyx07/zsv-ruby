# frozen_string_literal: true

require 'strscan'

module ZSVFuzz
  # Which error the first malformed record has, when it may have two. CSV's own
  # answer depends on its version: 3.4.0 checks a line at a time, earlier ones the
  # whole String first.
  #
  # An invalid byte wins when it comes before the quoting error, or after it on the
  # same physical line. There it is looked for in max_row_size bytes, counted from
  # the byte the quoting error is at.
  class MalformedRecord
    # @param bytes [String] BINARY, from the start of the record to the end of the input
    def initialize(bytes, encoding:, col_sep:, max_row_size:)
      @bytes = bytes
      @encoding = encoding
      @col_sep = col_sep
      @max_row_size = max_row_size
      @quoting_error = quoting_error
      @invalid_byte = invalid_byte(bytes)
    end

    def invalid_byte?
      return true if @invalid_byte && @invalid_byte < @quoting_error

      window = @bytes.byteslice(@quoting_error, @max_row_size)
      offset = invalid_byte(window) or return false
      return false if window.byteslice(0, offset).match?(/[\r\n]/n)

      # A window that is not full saw the end of the input: nothing can complete the character
      window.bytesize < @max_row_size || !cut_short?(window.byteslice(offset..))
    end

    # The record is over the limit before it is malformed
    def over_limit? = [@quoting_error, @invalid_byte].compact.min > @max_row_size

    private

    # The offset of a quote inside an unquoted field, of the text after a quoted
    # one, or of the end of the input when neither comes before it
    def quoting_error
      separator = Regexp.escape(@col_sep)
      scanner = StringScanner.new(@bytes)
      loop do
        unless scanner.skip(/"(?>(?:[^"]+|"")*)"/n)
          return @bytes.bytesize if scanner.peek(1) == '"'

          scanner.skip(/[^"#{separator}\r\n]+/n)
        end
        return scanner.pos unless scanner.skip(/[#{separator}\r\n]/n)
      end
    end

    # The offset of the first byte that is not part of a character, or nil
    def invalid_byte(bytes)
      offset = 0
      bytes.dup.force_encoding(@encoding).each_char do |character|
        return offset unless character.valid_encoding?

        offset += character.bytesize
      end
      nil
    end

    # Only the start of a character, which the bytes after it could complete
    def cut_short?(bytes)
      bytes.dup.force_encoding(@encoding).encode(Encoding::UTF_16LE)
      false
    rescue Encoding::InvalidByteSequenceError => e
      e.incomplete_input?
    end
  end
end
