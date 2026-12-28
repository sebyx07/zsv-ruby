# frozen_string_literal: true

require_relative 'csv_compat_helper'
require 'stringio'

RSpec.describe 'ZSV malformed CSV handling' do
  malformed = {
    'a quote inside an unquoted field' => %(a,b"c,d\n),
    'quotes around part of a field' => %(a,b "x" c,d\n),
    'text after a closing quote' => %(a,"b"c,d\n),
    'a space before an opening quote' => %(a, "b",c\n),
    'a space after a closing quote' => %(a,"b" ,c\n),
    'an unclosed quote' => %(a,"b\n1,2\n),
    'an unclosed quote on the last line' => %(a,b\n1,"2),
    'an error on the third line' => %(a,b\n1,2\n3,x"y\n),
    'an error after a multi-line field' => %(a,"b\nc"\n1,x"y\n),
    'an error inside a multi-line record' => %(a,b\n"x\ny"z,1\n),
    'an error in a CRLF file' => %(a,b\r\n1,x"y\r\n)
  }

  describe 'liberal_parsing: false' do
    malformed.each do |name, data|
      it "raises like CSV for #{name}" do
        csv_error = begin
          CSV.parse(data)
        rescue CSV::MalformedCSVError => e
          e
        end

        expect { ZSV.parse(data, liberal_parsing: false) }.to raise_error(ZSV::MalformedCSVError) { |error|
          expect(error.message).to eq(csv_error.message)
          expect(error.line_number).to eq(csv_error.line_number)
          expect(error.lineno).to eq(csv_error.lineno)
        }
      end
    end

    it 'accepts everything CSV accepts' do
      data = %(a,"b ""q"" c",\n"multi\nline","x,y",z\n"",,"end")

      expect(ZSV.parse(data, liberal_parsing: false)).to eq(csv_rows(data))
    end

    it 'honours col_sep' do
      expect(ZSV.parse(%(a;b"c,d\n), col_sep: ',', liberal_parsing: true)).to eq([['a;b"c', 'd']])
      expect { ZSV.parse(%(a;b"c\n), col_sep: ';', liberal_parsing: false) }
        .to raise_error(ZSV::MalformedCSVError, 'Illegal quoting in line 1.')
      expect(ZSV.parse(%(a;"b,c"\n), col_sep: ';', liberal_parsing: false)).to eq([['a', 'b,c']])
    end

    it 'ignores a UTF-8 BOM' do
      expect(ZSV.parse(%(\xEF\xBB\xBF"a",b\n), liberal_parsing: false)).to eq([%w[a b]])
    end

    # Every way to consume rows one at a time
    def strict_sources(data, **options)
      options = { liberal_parsing: false, **options }
      with_csv_file(data) do |path|
        yield 'String', ZSV.new(data, **options)
        yield 'path', ZSV::Parser.from_path(path, **options)
        yield 'IO', ZSV.new(StringIO.new(data), **options)
        yield 'foreach', ZSV.foreach(path, **options)
        yield 'parse_enum', ZSV.parse_enum(data, **options)
        ZSV.open(path, **options) { |parser| yield 'open', parser }
      end
    end

    it 'yields the rows before the malformed record, then raises, like CSV' do
      malformed.each_value do |data|
        rows, csv_error = csv_rows_then_error(data)

        strict_sources(data) do |source, enum|
          strict_rows, error = rows_then_error(enum)
          expect([source, strict_rows, error&.message]).to eq([source, rows, csv_error.message])
        end
      end
    end

    it 'does not depend on where the input is cut into reads' do
      [%(é,"b ""q""\r\nc"\r\n1,"x"y\r\n), %(a\n"é""é"\nü"\n), %(a,b\n"",""""\n1,"2), %(a\r\n"b"\r\n)].each do |data|
        rows, csv_error = csv_rows_then_error(data)

        (1..data.bytesize).each do |buffer_size|
          strict_sources(data, buffer_size: buffer_size) do |source, enum|
            strict_rows, error = rows_then_error(enum)
            expect([buffer_size, source, strict_rows, error&.message])
              .to eq([buffer_size, source, rows, csv_error&.message])
          end
        end
      end
    end

    it 'reports a malformed row that is over max_row_size the same way for every buffer_size' do
      ["a,b\n#{'x' * 5000},\xFF\n", %(a,b\n#{'x' * 5000}"y\n), "a,b\n#{'x' * 50},\xFF#{'x' * 5000}\n"].each do |data|
        errors = [1, 4096, 32_768].map do |buffer_size|
          rows, error = rows_then_error(ZSV.new(StringIO.new(data), liberal_parsing: false, max_row_size: 100,
                                                                    buffer_size: buffer_size))
          expect(rows).to eq([%w[a b]])
          [error.class, error.message]
        end

        expect(errors.uniq.size).to eq(1), errors.inspect
      end
    end

    it 'raises for a malformed line that never ends' do
      starts = [%(a"), %(a,b\n"c"d), %("a"\xC3\xA9)]
      starts.product([1, 32_768]).each do |start, buffer_size|
        served = 0
        io = Object.new
        start = start.b
        io.define_singleton_method(:read) do |size|
          raise 'read far past the malformed row' if served > 1_000_000

          chunk = start.byteslice(served, size) || ''
          chunk = chunk.ljust(size, 'x')
          served += size
          chunk
        end
        _, error = rows_then_error(ZSV.new(io, liberal_parsing: false, max_row_size: 5000, buffer_size: buffer_size))

        expect(error).to be_a(ZSV::MalformedCSVError)
        expect(error.message).to match(/Illegal quoting|Any value after quoted field/)
      end
    end

    it 'asks an open pipe for no more bytes than it needs to raise the error' do
      ['a"xxx', "a,b\nc\"xxx"].product([1, 4, 32_768]).each do |data, buffer_size|
        io = StringIO.new(data)
        io.define_singleton_method(:read) do |size|
          raise 'waiting for more input' if pos > data.index('"') && size > data.bytesize - pos

          super(size)
        end
        _, error = rows_then_error(ZSV.new(io, liberal_parsing: false, max_row_size: 4, buffer_size: buffer_size))

        expect([buffer_size, error.message]).to eq([buffer_size, "Illegal quoting in line #{data.lines.size}."])
      end
    end

    it 'looks for an invalid byte after a quoting error in max_row_size bytes, whatever buffer_size is' do
      [[98, ZSV::InvalidEncodingError], [100, ZSV::MalformedCSVError]].each do |distance, expected|
        data = %(a"#{'x' * distance}\xFF\n)
        [1, 7, 32_768].each do |buffer_size|
          _, error = rows_then_error(ZSV.new(StringIO.new(data), liberal_parsing: false, max_row_size: 100,
                                                                 buffer_size: buffer_size))
          expect([distance, buffer_size, error.class]).to eq([distance, buffer_size, expected])
        end
      end
    end

    it 'raises for an input that starts with an invalid byte' do
      ["\x89", "\x89b\n", "\xC3"].each do |data|
        [1, 32_768].each do |buffer_size|
          expect { ZSV.new(StringIO.new(data), liberal_parsing: false, buffer_size: buffer_size).read }
            .to raise_error(ZSV::InvalidEncodingError, 'Invalid byte sequence in UTF-8 in line 1.')
        end
      end
    end

    it 'does not count the bytes of an invalid character cut by a read as part of a row at the limit' do
      [100, 5000].product(["\xC3", "\xE2\x82", "\xF0\x9F\x98"], ["yy\n", '']).each do |size, cut, rest|
        data = "a,b\n#{'x' * size}#{cut}#{rest}"
        errors = [1, 2, 3, 7, 32_768].map do |buffer_size|
          _, error = rows_then_error(ZSV.new(StringIO.new(data), liberal_parsing: false, max_row_size: size,
                                                                 buffer_size: buffer_size))
          error.message
        end

        expect(errors.uniq).to eq(['Invalid byte sequence in UTF-8 in line 2.'])
      end
    end

    it 'raises from the methods that return all rows' do
      with_csv_file(%(a,b\n1,2\n3,x"y\n)) do |path|
        [-> { ZSV.read(path, liberal_parsing: false) },
         -> { ZSV.parse(File.read(path), liberal_parsing: false) },
         -> { ZSV.new(path, liberal_parsing: false).read }].each do |call|
          expect(&call).to raise_error(ZSV::MalformedCSVError, 'Illegal quoting in line 3.')
        end
      end
    end

    it 'is closed after the error' do
      parser = ZSV.new(%(a,b\n1,x"y\n2,3\n), liberal_parsing: false)

      expect(parser.shift).to eq(%w[a b])
      expect { parser.shift }.to raise_error(ZSV::MalformedCSVError)
      expect(parser).to be_closed
      expect(parser.shift).to be_nil
    end

    it 'counts records that end in a lone CR, like CSV' do
      data = %(a,b\r1,2\r\r3,x"y\r)
      rows, csv_error = csv_rows_then_error(data)
      strict_rows, error = rows_then_error(ZSV.new(data, liberal_parsing: false))

      expect([strict_rows, error.message]).to eq([rows, csv_error.message])
    end

    it 'reads an endless IO as the rows are consumed' do
      record = %(a,"b"\n)
      position = 0
      io = Object.new
      io.define_singleton_method(:read) do |size|
        (record * ((size / record.size) + 2))[position % record.size, size].tap { position += size }
      end
      parser = ZSV.new(io, liberal_parsing: false)

      expect(Array.new(3) { parser.shift }).to eq([%w[a b]] * 3)
      parser.close
    end

    it 'does not read on once it has found the malformed line' do
      chunks = ['a,b', "\n1,x\"y\n"]
      io = Object.new
      io.define_singleton_method(:read) { |_size| chunks.shift || raise(IOError, 'connection reset') }
      rows, error = rows_then_error(ZSV.new(io, liberal_parsing: false))

      expect([rows, error.message]).to eq([[%w[a b]], 'Illegal quoting in line 2.'])
    end

    it 'reads a path that can be read only once' do
      Dir.mktmpdir('zsv-fifo') do |dir|
        fifo = File.join(dir, 'fifo')
        File.mkfifo(fifo)
        writer = spawn(RbConfig.ruby, '-e', 'File.write(ARGV[0], %(a,"b"\\n1,2\\n))', fifo)

        expect(ZSV.read(fifo, liberal_parsing: false)).to eq([%w[a b], %w[1 2]])
      ensure
        Process.wait(writer) if writer
      end
    end

    it 'raises InvalidEncodingError for bytes invalid in the encoding, like CSV' do
      data = "a,b\n1,\xFF\n"

      expect { CSV.parse(data) }.to raise_error(CSV::InvalidEncodingError, 'Invalid byte sequence in UTF-8 in line 2.')
      expect { ZSV.parse(data, liberal_parsing: false) }.to raise_error(ZSV::InvalidEncodingError) { |error|
        expect(error.message).to eq('Invalid byte sequence in UTF-8 in line 2.')
        expect(error.line_number).to eq(2)
      }
    end

    it 'reports an invalid byte before a quoting error on the same line, like CSV' do
      { "a\nb\"c,\xFF\n1,2\n" => 'Invalid byte sequence in UTF-8 in line 2.',
        "a\nb\"c,\xC3" => 'Invalid byte sequence in UTF-8 in line 2.',
        "a\nb\"c\n\xFF\n" => 'Illegal quoting in line 2.' }.each do |data, message|
        expect { CSV.parse(data.lines[1]) }.to raise_error(CSV::MalformedCSVError, message.sub('2.', '1.'))

        (1..data.bytesize).each do |buffer_size|
          rows, error = rows_then_error(ZSV.new(data, liberal_parsing: false, buffer_size: buffer_size))
          expect([buffer_size, rows, error.message]).to eq([buffer_size, [['a']], message])
        end
      end
    end

    it 'yields the rows before an invalid byte' do
      # CSV 3.3 checks a whole String or chunk at once and yields none of them; CSV 3.4 yields them
      ["\n\xC3", "a,b\n\n\"\xFF\"\n1,2\n", "a\n\"b\"\nc,\xE6\x97"].each do |data|
        valid = data.b[/\A.*\n(?=[^\n]*[\x80-\xFF])/mn].force_encoding('UTF-8')
        _, csv_error = csv_rows_then_error(data)
        rows, error = rows_then_error(ZSV.new(data, liberal_parsing: false))

        expect([rows, error.class, error.message])
          .to eq([csv_rows(valid), ZSV::InvalidEncodingError, csv_error.message])
      end
    end

    it 'checks a file against the encoding option' do
      with_csv_file("a,b\n1,caf\xE9\n".b) do |path|
        expect { ZSV.read(path, liberal_parsing: false) }
          .to raise_error(ZSV::InvalidEncodingError, 'Invalid byte sequence in UTF-8 in line 2.')
        expect(ZSV.read(path, liberal_parsing: false, encoding: 'ISO-8859-1').last.last.bytes).to eq("caf\xE9".bytes)
      end
    end
  end

  describe 'the default, lenient mode' do
    it 'never raises for the inputs CSV rejects' do
      malformed.each_value do |data|
        expect { ZSV.parse(data) }.not_to raise_error
        expect { ZSV.parse(data, liberal_parsing: true) }.not_to raise_error
      end
    end

    it 'keeps a quote inside an unquoted field, like CSV liberal_parsing' do
      [%(a,b"c,d\n), %(a,b "x" c,d\n), %(a, "b",c\n)].each do |data|
        expect(ZSV.parse(data)).to eq(CSV.parse(data, liberal_parsing: true))
      end
    end

    it 'drops the quotes of a field with text after its closing quote, unlike CSV liberal_parsing' do
      data = %(a,"b"c,d\n)

      expect(CSV.parse(data, liberal_parsing: true)).to eq([['a', '"b"c', 'd']])
      expect(ZSV.parse(data)).to eq([%w[a bc d]])
    end

    it 'reads an unclosed quoted field to the end of the input' do
      rows = ZSV.parse(%(x,y\na,"b\n1,2\n))

      expect(rows.first).to eq(%w[x y])
      expect(rows.last.first).to eq('a')
      expect(rows.last.last).to start_with("b\n1,2")
    end
  end

  describe 'error classes' do
    it 'mirrors the CSV hierarchy under ZSV::Error' do
      expect(ZSV::Error).to be < StandardError
      expect(ZSV::MalformedCSVError).to be < ZSV::Error
      expect(ZSV::InvalidEncodingError).to be < ZSV::Error
    end

    it 'builds messages without a line number' do
      error = ZSV::MalformedCSVError.new('CSV parsing error')

      expect(error.message).to eq('CSV parsing error')
      expect(error.line_number).to be_nil
    end
  end
end
