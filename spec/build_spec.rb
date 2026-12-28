# frozen_string_literal: true

require 'open3'
require 'rbconfig'
require 'shellwords'
require 'tmpdir'

RSpec.describe 'vendored build', :slow do
  cc = RbConfig::CONFIG.fetch('CC')
  cases = {
    'uses the target ranlib when the compiler command contains flags' => { compiler: "#{cc} -g -std=gnu11" },
    'honours an explicit ranlib with an ordinary compiler command' => { compiler: cc, override: true }
  }

  def make_ranlib_wrapper(dir, log)
    ranlib = File.join(dir, 'target-ranlib')
    tool = RbConfig::CONFIG.fetch('RANLIB')
    File.write(ranlib, "#!/bin/sh\necho used >> #{log.shellescape}\nexec #{tool} \"$@\"\n")
    File.chmod(0o755, ranlib)
    ranlib
  end

  # Runs extconf.rb up to its first mkmf probe, which comes right after libzsv is built.
  def build_with_ranlib(compiler:, override: false)
    Dir.mktmpdir('zsv-build-spec') do |dir|
      log = File.join(dir, 'ranlib.log')
      ranlib = make_ranlib_wrapper(dir, log)
      script = <<~RUBY
        require 'rbconfig'
        RbConfig::CONFIG['CC'] = #{compiler.inspect}
        RbConfig::CONFIG['RANLIB'] = #{override ? "'incorrect-ranlib'" : ranlib.inspect}
        def self.have_header(*) = exit
        load ARGV.fetch(0)
      RUBY
      # The sanitizer preload is for the running test suite, not build tools
      # such as GNU make, which can trigger sanitizer errors in their own code.
      env = { 'RANLIB' => override ? ranlib : nil, 'LD_PRELOAD' => nil }
      extconf = File.expand_path('../ext/zsv/extconf.rb', __dir__)
      output, status = Open3.capture2e(env, RbConfig.ruby, '-e', script, extconf, chdir: dir)
      { output: output, status: status, ranlib_used: File.exist?(log),
        libraries: Dir.glob(File.join(dir, 'zsv-build', 'build', '**', 'libzsv.a')) }
    end
  end

  # Each case builds libzsv from scratch: seconds of child processes, so both run at once.
  before(:context) do
    @builds = cases.transform_values { |options| Thread.new { build_with_ranlib(**options) } }
  end

  cases.each_key do |name|
    it name do
      build = @builds.fetch(name).value
      expect(build[:status].success?).to be(true), build[:output]
      expect(build[:ranlib_used]).to be(true), build[:output]
      expect(build[:libraries]).not_to be_empty
    end
  end
end
