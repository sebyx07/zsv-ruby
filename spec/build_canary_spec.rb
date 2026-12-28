# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'tmpdir'
require 'rbconfig'

RSpec.describe 'canary build helpers' do
  let(:root) { File.expand_path('..', __dir__) }

  describe 'archive indexer' do
    it 'passes the target Ruby toolchain indexer to configure and make' do
      source = File.read(File.join(root, 'ext/zsv/extconf.rb'))
      methods = %w[build_env write_compiler build_zsv].map { |name| source[/^def #{name}\b.*?^end/m] }
      expect(methods).to all(be_a(String))
      script = <<~RUBY
        require 'rbconfig'
        require 'fileutils'
        require 'tmpdir'
        RbConfig::CONFIG['CC'] = 'clang -std=gnu23'
        RbConfig::CONFIG['AR'] = 'target-ar'
        RbConfig::CONFIG['RANLIB'] = 'target-ranlib'
        def cross_compiling?; true; end
        def configure_args; []; end
        def find_executable(_); 'make'; end
        module ZSVUpstream
          def self.version; '1.2.3'; end
        end
        def run!(env, *cmd)
          puts ([cmd.first, File.read(env['CC']).lines.last.chomp] +
                env.values_at('AR', 'RANLIB', 'CROSS_COMPILING')).join('|')
          FileUtils.mkdir_p('build/os/rel/cc/lib')
          FileUtils.touch('build/os/rel/cc/lib/libzsv.a')
        end
        #{methods.join("\n")}
        Dir.mktmpdir do |dir|
          Dir.mkdir(File.join(dir, 'source'))
          build_zsv(File.join(dir, 'source'), File.join(dir, 'build'))
        end
        [nil, ''].each do |value|
          RbConfig::CONFIG['RANLIB'] = value
          puts build_env['RANLIB']
        end
      RUBY
      output, status = Open3.capture2({ 'LD_PRELOAD' => nil }, RbConfig.ruby, '-e', script)
      expect(status).to be_success
      expect(output.lines.map(&:chomp)).to eq(
        ['./configure|exec clang -std=gnu23 "$@"|target-ar|target-ranlib|yes',
         'make|exec clang -std=gnu23 "$@"|target-ar|target-ranlib|yes',
         'ranlib', 'ranlib']
      )
    end
  end

  describe 'upstream vendor script' do
    it 'vendors the release and rejects missing paths and upstream errors' do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(["#{dir}/.github/scripts", "#{dir}/ext/zsv", "#{dir}/bin", "#{dir}/archive/zsv-tag"])
        FileUtils.cp(File.join(root, '.github/scripts/vendor-zsv-ref.sh'), "#{dir}/.github/scripts/")
        File.write("#{dir}/ext/zsv/ZSV_UPSTREAM", "version=1.2.3\n")
        File.write("#{dir}/ext/zsv/upstream.rb", <<~RUBY)
          module ZSVUpstream
            VENDOR_DIR = 'ext/zsv/vendor/zsv'
            VENDORED_PATHS = ['configure', 'include']
            MARKER_FILE = 'ext/zsv/vendor/zsv/marker'
            def self.pin; 'pin'; end
            def self.marker_for(pin); pin; end
          end
          abort 'upstream error' if ENV['FAIL_UPSTREAM'] == '1'
        RUBY
        File.write("#{dir}/archive/zsv-tag/configure", 'configure')
        FileUtils.mkdir_p("#{dir}/archive/zsv-tag/include")
        expect(system({ 'LD_PRELOAD' => nil }, 'tar', '-czf', "#{dir}/archive.tar.gz", '-C', "#{dir}/archive",
                      'zsv-tag')).to be(true)
        File.write("#{dir}/bin/gh", "#!/bin/sh\necho v2.3.4\n")
        File.write("#{dir}/bin/curl", "#!/bin/sh\necho \"$*\" > \"$URL_LOG\"\ncat \"$ARCHIVE\"\n")
        FileUtils.chmod(0o755, ["#{dir}/bin/gh", "#{dir}/bin/curl"])
        File.write("#{dir}/bash_env", "mapfile() { return 127; }\n")
        env = { 'LD_PRELOAD' => nil, 'PATH' => "#{dir}/bin:#{ENV.fetch('PATH')}", 'BASH_ENV' => "#{dir}/bash_env",
                'ARCHIVE' => "#{dir}/archive.tar.gz", 'URL_LOG' => "#{dir}/url" }
        command = ['bash', "#{dir}/.github/scripts/vendor-zsv-ref.sh", 'latest-release']
        _, error, status = Open3.capture3(env, *command)
        expect(status).to be_success, error
        expect(File.read("#{dir}/url")).to include('/tags/v2.3.4.tar.gz')
        expect(File.read("#{dir}/ext/zsv/vendor/zsv/marker")).to eq('pin')
        FileUtils.rm_rf("#{dir}/archive/zsv-tag/include")
        expect(system({ 'LD_PRELOAD' => nil }, 'tar', '-czf', "#{dir}/archive.tar.gz", '-C', "#{dir}/archive",
                      'zsv-tag')).to be(true)
        _, error, status = Open3.capture3(env, *command)
        expect(status).not_to be_success
        expect(error).to include('has no top-level include')
        _, error, status = Open3.capture3(env.merge('FAIL_UPSTREAM' => '1'), *command)
        expect(status).not_to be_success
        expect(error).to include('upstream error')
      end
    end
  end
end
