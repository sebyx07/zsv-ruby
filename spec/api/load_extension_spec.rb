# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'rbconfig'
require 'tmpdir'

# lib/zsv.rb picks the extension while it is loaded, so each case runs in a child.
RSpec.describe 'loading the C extension' do
  lib = File.expand_path('../../lib', __dir__)
  minor = RUBY_VERSION[/\A\d+\.\d+/]

  # Runs a child whose load path starts with a directory holding the given
  # file as zsv/<minor>/<name>, the place of a precompiled extension.
  define_method(:load_with) do |name, content|
    Dir.mktmpdir('zsv-load-spec') do |dir|
      FileUtils.mkdir_p(File.join(dir, 'zsv', minor))
      File.binwrite(File.join(dir, 'zsv', minor, name), content)
      Open3.capture2e(RbConfig.ruby, '-I', dir, '-I', lib, '-e', 'require "zsv"; p ZSV.parse("a,b\n")')
    end
  end

  it 'uses the one built from source when no precompiled one exists' do
    output, status = load_with('unrelated.txt', '')

    expect(status.success?).to be(true), output
    expect(output).to eq(%([["a", "b"]]\n))
  end

  it 'prefers the precompiled one for this Ruby' do
    output, status = load_with('zsv.rb', %(puts 'precompiled'\nrequire 'zsv/zsv'\n))

    expect(status.success?).to be(true), output
    expect(output).to eq(%(precompiled\n[["a", "b"]]\n))
  end

  it 'reports a precompiled one that cannot be loaded instead of looking for another' do
    output, status = load_with("zsv.#{RbConfig::CONFIG['DLEXT']}", 'not a shared library')

    expect(status.success?).to be(false)
    expect(output).to include("zsv/#{minor}/zsv.#{RbConfig::CONFIG['DLEXT']}").and include('LoadError')
    expect(output).not_to include('cannot load such file')
  end
end
