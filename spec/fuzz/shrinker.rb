# frozen_string_literal: true

module ZSVFuzz
  # Reduces a failing Case to a small one that still breaks the same property:
  # drops options, then ever smaller runs of bytes, then makes bytes plain.
  class Shrinker
    ATTEMPTS = 2000

    # @return [Array(Case, Mismatch)]
    def self.shrink(kase, mismatch) = new(kase, mismatch).shrink

    def initialize(kase, mismatch)
      @kase = kase
      @mismatch = mismatch
      @attempts = 0
    end

    def shrink
      loop do
        before = @kase
        drop_options
        drop_bytes
        plain_bytes
        break if @kase == before || @attempts >= ATTEMPTS
      end
      [@kase, @mismatch]
    end

    private

    # Moves to the changed Case if it still fails
    def reduced?(**changes)
      return false if (@attempts += 1) > ATTEMPTS

      candidate = @kase.with(**changes)
      mismatch = Properties.check(candidate, [@mismatch.property]) or return false
      @kase = candidate
      @mismatch = mismatch
      true
    end

    def drop_options
      @kase.options.each_key { |key| reduced?(options: @kase.options.except(key)) }
      @kase.options.each do |key, value|
        next unless value.is_a?(Array)

        value.each { |item| reduced?(options: @kase.options.merge(key => [item])) }
      end
    end

    def drop_bytes
      size = @kase.data.bytesize / 2
      while size.positive?
        offset = 0
        while offset < @kase.data.bytesize
          data = @kase.data.b
          offset += size unless reduced?(data: data.byteslice(0, offset) + (data.byteslice((offset + size)..) || ''.b))
        end
        size /= 2
      end
    end

    def plain_bytes
      @kase.data.b.each_byte.with_index do |byte, index|
        next if byte == 'a'.ord

        data = @kase.data.b
        data.setbyte(index, 'a'.ord)
        reduced?(data: data)
      end
    end
  end
end
