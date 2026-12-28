# frozen_string_literal: true

require 'open3'
require 'tmpdir'
require 'fileutils'
require 'rbconfig'

RSpec.describe 'gem package' do
  it 'builds without warnings' do
    Dir.mktmpdir('zsv-gem-spec') do |dir|
      output, status = Open3.capture2e('gem', 'build', 'zsv.gemspec', '--output', File.join(dir, 'zsv.gem'))
      expect(status.success?).to be(true), output
      expect(output).not_to include('WARNING:')
    end
  end

  describe 'native extension loading' do
    def with_loader
      Dir.mktmpdir('zsv-loader-spec') do |dir|
        lib = File.join(dir, 'lib')
        extensions = File.join(dir, 'extensions')
        FileUtils.mkdir_p([lib, extensions])
        FileUtils.cp_r(Dir[File.expand_path('../lib/*.rb', __dir__)], lib)
        FileUtils.mkdir_p(File.join(lib, 'zsv'))
        FileUtils.cp(Dir[File.expand_path('../lib/zsv/*.rb', __dir__)], File.join(lib, 'zsv'))
        native = $LOADED_FEATURES.find { |path| path.match?(%r{/zsv(?:/\d+\.\d+)?/zsv\.(?:so|bundle)\z}) }
        raise 'compiled zsv extension was not loaded' unless native

        yield lib, extensions, native
      end
    end

    def copy_extension(native, extensions, versioned:)
      parts = ['zsv']
      parts << RUBY_VERSION[/\A\d+\.\d+/] if versioned
      directory = File.join(extensions, *parts)
      FileUtils.mkdir_p(directory)
      FileUtils.cp(native, File.join(directory, File.basename(native)))
    end

    def run_loader(lib, extensions)
      script = <<~'RUBY'
        require 'zsv'
        abort 'parse failed' unless ZSV.parse("a,b\n") == [%w[a b]]
        puts $LOADED_FEATURES.grep(%r{/zsv(?:/\d+\.\d+)?/zsv\.(?:so|bundle)\z})
      RUBY
      Open3.capture3({ 'RUBYOPT' => nil, 'RUBYLIB' => nil }, RbConfig.ruby, '-I', lib, '-I', extensions, '-e', script)
    end

    it 'prefers the versioned extension on a separate load path' do
      with_loader do |lib, extensions, native|
        copy_extension(native, extensions, versioned: true)
        copy_extension(native, extensions, versioned: false)
        output, error, status = run_loader(lib, extensions)
        expect(status).to be_success, error
        expect(output.strip).to eq(File.join(extensions, 'zsv', RUBY_VERSION[/\A\d+\.\d+/], File.basename(native)))
      end
    end

    it 'falls back to the source extension on a separate load path' do
      with_loader do |lib, extensions, native|
        copy_extension(native, extensions, versioned: false)
        output, error, status = run_loader(lib, extensions)
        expect(status).to be_success, error
        expect(output.strip).to eq(File.join(extensions, 'zsv', File.basename(native)))
      end
    end

    it 'loads the adjacent extension when required by absolute path without a load path entry' do
      with_loader do |lib, _extensions, native|
        copy_extension(native, lib, versioned: false)
        script = 'require ARGV.fetch(0); abort "parse failed" unless ZSV.parse("a,b\n") == [%w[a b]]'
        _output, error, status = Open3.capture3({ 'RUBYOPT' => nil, 'RUBYLIB' => nil }, RbConfig.ruby,
                                                '--disable-gems', '-e', script, File.join(lib, 'zsv.rb'))
        expect(status).to be_success, error
      end
    end

    it 'prefers the adjacent versioned extension when required by absolute path' do
      with_loader do |lib, _extensions, native|
        copy_extension(native, lib, versioned: true)
        copy_extension(native, lib, versioned: false)
        script = <<~'RUBY'
          require ARGV.fetch(0)
          abort 'parse failed' unless ZSV.parse("a,b\n") == [%w[a b]]
          puts $LOADED_FEATURES.grep(%r{/zsv/\d+\.\d+/zsv\.(?:so|bundle)\z})
        RUBY
        output, error, status = Open3.capture3({ 'RUBYOPT' => nil, 'RUBYLIB' => nil }, RbConfig.ruby,
                                               '--disable-gems', '-e', script, File.join(lib, 'zsv.rb'))
        expect(status).to be_success, error
        expect(output.strip).to eq(File.join(lib, 'zsv', RUBY_VERSION[/\A\d+\.\d+/], File.basename(native)))
      end
    end

    it 'does not hide errors raised while loading the adjacent versioned extension' do
      with_loader do |lib, _extensions, native|
        copy_extension(native, lib, versioned: false)
        directory = File.join(lib, 'zsv', RUBY_VERSION[/\A\d+\.\d+/])
        FileUtils.mkdir_p(directory)
        File.write(File.join(directory, 'zsv.rb'), "require 'zsv_missing_loader_dependency'\n")
        _output, error, status = Open3.capture3({ 'RUBYOPT' => nil, 'RUBYLIB' => nil }, RbConfig.ruby,
                                                '--disable-gems', '-e', 'require ARGV.fetch(0)',
                                                File.join(lib, 'zsv.rb'))
        expect(status).not_to be_success
        expect(error).to include('zsv_missing_loader_dependency')
      end
    end

    it 'does not hide errors raised while loading the versioned extension' do
      with_loader do |lib, extensions, native|
        copy_extension(native, extensions, versioned: false)
        directory = File.join(extensions, 'zsv', RUBY_VERSION[/\A\d+\.\d+/])
        FileUtils.mkdir_p(directory)
        File.write(File.join(directory, 'zsv.rb'), "require 'zsv_missing_loader_dependency'\n")
        _output, error, status = run_loader(lib, extensions)
        expect(status).not_to be_success
        expect(error).to include('zsv_missing_loader_dependency')
      end
    end

    it 'does not hide errors raised while loading the source extension' do
      with_loader do |lib, extensions, native|
        copy_extension(native, lib, versioned: false)
        directory = File.join(extensions, 'zsv')
        FileUtils.mkdir_p(directory)
        File.write(File.join(directory, 'zsv.rb'), "require 'zsv_missing_loader_dependency'\n")
        _output, error, status = run_loader(lib, extensions)
        expect(status).not_to be_success
        expect(error).to include('zsv_missing_loader_dependency')
      end
    end
  end
end
