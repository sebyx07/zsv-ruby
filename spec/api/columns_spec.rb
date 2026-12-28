# frozen_string_literal: true

require_relative 'csv_compat_helper'
require 'stringio'

# columns: is ZSV's own (CSV has no such option), so the expected rows are the
# full rows, cut down here.
RSpec.describe 'ZSV columns:' do
  data = %(id,name,email,name\n1,"Ann, B",a@x,dup\n2\n\n3,"C ""q""",c@x,dup,extra,more\n4,,"",\n)

  def each_entry_point(data, **options)
    with_csv_file(data) do |path|
      yield 'parse', ZSV.parse(data, **options)
      yield 'read', ZSV.read(path, **options)
      yield 'foreach', ZSV.foreach(path, **options).to_a
      yield 'open', ZSV.open(path, **options, &:read)
      yield 'IO', ZSV.new(StringIO.new(data), **options).read
      yield 'shift', ZSV.new(data, **options).each.to_a
      yield 'small reads', ZSV.new(data, buffer_size: 1, **options).read
    end
  end

  def expect_rows(expected, data, **options)
    each_entry_point(data, **options) { |name, rows| expect([name, rows]).to eq([name, expected]) }
  end

  context 'without headers' do
    it 'returns the fields at the given indices, in the given order' do
      [[0], [2, 0], [1, 2, 3], [5, 0], [900]].each do |columns|
        expected = ZSV.parse(data).map { |row| row.empty? ? [] : columns.map { |index| row[index] } }

        expect_rows(expected, data, columns: columns)
      end
    end

    it 'has nil for an index no row can have' do
      expect(ZSV.parse("a\n", columns: [0, 2**70])).to eq([['a', nil]])
    end

    it 'refuses names' do
      expect { ZSV.parse(data, columns: ['id']) }.to raise_error(ArgumentError, /columns must hold 0-based indices/)
    end
  end

  context 'with headers' do
    [true, :first_row, 'w,x,y,z', %w[w x y z]].each do |headers|
      it "returns the named fields, in the given order, for headers: #{headers.inspect}" do
        full = ZSV.parse(data, headers: headers)
        names = headers.is_a?(Symbol) || headers == true ? %w[email id] : %w[y w]

        expect_rows(full.map { |row| names.to_h { |name| [name, row[name]] } }, data, headers: headers, columns: names)
        expect(ZSV.parse(data, headers: headers, columns: names).first.keys).to eq(names)
      end
    end

    it 'takes indices too, keyed by the header of the column' do
      expect_rows(ZSV.parse(data, headers: true).map { |row| row.slice('email', 'id') }, data,
                  headers: true, columns: [2, 'id'])
    end

    it 'reads the first column of a repeated name, unless an index says otherwise' do
      full = ZSV.parse(data, headers: true)

      expect_rows(full.map { |row| row.slice('name') }, data, headers: true, columns: ['name'])
      expect(ZSV.parse(data, headers: true, columns: [3]).first).to eq('name' => 'dup')
      expect(ZSV.parse(data, headers: true, columns: ['name', 3]).first).to eq('name' => 'Ann, B')
    end

    it 'keeps all the names in #headers' do
      parser = ZSV.new(data, headers: true, columns: ['id'])
      parser.shift

      expect(parser.headers).to eq(%w[id name email name])
    end

    it 'finds headers that are false or nil' do
      expect(ZSV.parse("a,b\n", headers: [false, nil], columns: [false])).to eq([{ false => 'a' }])
      expect(ZSV.parse("a,b\n", headers: [false, nil], columns: [nil])).to eq([{ nil => 'b' }])
    end

    it 'is resolved again by #rewind' do
      parser = ZSV.new(data, headers: true, columns: ['email'])
      rows = parser.read
      parser.rewind

      expect(parser.read).to eq(rows)
    end

    it 'raises for a column that is not in the header row' do
      [['nope', '"nope"'], [4, '4'], [:id, ':id']].each do |column, shown|
        expect { ZSV.parse(data, headers: true, columns: ['id', column]) }
          .to raise_error(ZSV::Error, "column #{shown} not found in the header row")
      end
    end

    it 'raises for a column that is not one of the given headers before opening the file' do
      expect { ZSV.read('missing.csv', headers: %w[a b], columns: ['c']) }
        .to raise_error(ArgumentError, 'column "c" is not one of the headers')
      expect { ZSV.read('missing.csv', headers: 'a,b', columns: [2]) }.to raise_error(ArgumentError, /column 2 is not/)
    end

    it 'returns nothing for an input without a header row' do
      expect(ZSV.parse('', headers: true, columns: ['id'])).to eq([])
    end
  end

  it 'refuses anything but a list of columns' do
    [[], 'id', 0, true, %w[id id], [1, 1], [-1]].each do |columns|
      expect { ZSV.parse(data, headers: true, columns: columns) }.to raise_error(ArgumentError, /columns must/)
    end
  end

  it 'does not see a later change to the Array it was given' do
    columns = ['id']
    parser = ZSV.new(data, headers: true, columns: columns)
    columns.replace(['nope'])

    expect(parser.shift).to eq('id' => '1')
  end

  it 'checks the whole row, not only the columns it returns' do
    expect { ZSV.parse("a,b\n1,#{'x' * 50}\n", columns: [0], max_row_size: 10) }
      .to raise_error(ZSV::MalformedCSVError, /longer than max_row_size/)
    expect { ZSV.parse("a,b\n1,2,3\n", columns: [0], max_columns: 2) }
      .to raise_error(ZSV::MalformedCSVError, /more than max_columns/)
    expect { ZSV.parse(%(a,b\n1,x"y\n), columns: [0], liberal_parsing: false) }
      .to raise_error(ZSV::MalformedCSVError, 'Illegal quoting in line 2.')
    expect { ZSV.parse("a,b\n1,\xFF\n", columns: [0], liberal_parsing: false) }
      .to raise_error(ZSV::InvalidEncodingError, 'Invalid byte sequence in UTF-8 in line 2.')
  end
end
