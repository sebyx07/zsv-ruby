# frozen_string_literal: true

require 'open3'
require 'rbconfig'
require 'shellwords'
require 'tmpdir'

RSpec.describe 'vendored build', :slow do
  def make_ranlib_wrapper(dir, log)
    ranlib = File.join(dir, 'target-ranlib')
    tool = RbConfig::CONFIG.fetch('RANLIB')
    File.write(ranlib, "#!/bin/sh\necho used >> #{log.shellescape}\nexec #{tool} \"$@\"\n")
    File.chmod(0o755, ranlib)
    ranlib
  end

  def build_with_ranlib(compiler:, override:)
    Dir.mktmpdir('zsv-build-spec') do |dir|
      log = File.join(dir, 'ranlib.log')
      ranlib = make_ranlib_wrapper(dir, log)
      script = <<~RUBY
        require 'rbconfig'
        RbConfig::CONFIG['CC'] = #{compiler.inspect}
        RbConfig::CONFIG['RANLIB'] = #{override ? "'incorrect-ranlib'" : ranlib.inspect}
        load ARGV.fetch(0)
      RUBY
      # The sanitizer preload is for the running test suite, not build tools
      # such as GNU make, which can trigger sanitizer errors in their own code.
      env = { 'RANLIB' => override ? ranlib : nil, 'LD_PRELOAD' => nil }
      extconf = File.expand_path('../ext/zsv/extconf.rb', __dir__)
      output, status = Open3.capture2e(env, RbConfig.ruby, '-e', script, extconf, chdir: dir)
      expect(status.success?).to be(true), output
      expect(File.read(log)).to include('used')
      expect(Dir.glob(File.join(dir, 'zsv-build', 'build', '**', 'libzsv.a'))).not_to be_empty
    end
  end

  it 'uses the target ranlib when the compiler command contains flags' do
    build_with_ranlib(compiler: "#{RbConfig::CONFIG.fetch('CC')} -std=gnu11", override: false)
  end

  it 'honours an explicit ranlib with an ordinary compiler command' do
    build_with_ranlib(compiler: RbConfig::CONFIG.fetch('CC'), override: true)
  end
end
