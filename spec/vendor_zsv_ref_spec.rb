# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'rbconfig'

RSpec.describe 'upstream canary vendor script' do
  let(:root) { File.expand_path('..', __dir__) }

  def write_executable(path, content)
    File.write(path, content)
    FileUtils.chmod(0o755, path)
  end

  def write_network_stubs(dir)
    write_executable("#{dir}/bin/curl", <<~SH)
      #!/bin/sh
      printf '%s' "$2" > "$TEST_DIR/url"
      exec /bin/cat "$TEST_DIR/fixture.tar.gz"
    SH
    write_executable("#{dir}/bin/gh", "#!/bin/sh\nprintf '%s' v9.8.7\n")
  end

  def with_vendor_fixture(missing: nil, fail_lookup: false)
    Dir.mktmpdir('vendor-ref') do |dir|
      FileUtils.mkdir_p(["#{dir}/.github/scripts", "#{dir}/ext/zsv/vendor/zsv", "#{dir}/bin", "#{dir}/archive/zsv/src",
                         "#{dir}/archive/zsv/include"])
      FileUtils.cp("#{root}/.github/scripts/vendor-zsv-ref.sh", "#{dir}/.github/scripts/")
      FileUtils.cp("#{root}/ext/zsv/upstream.rb", "#{dir}/ext/zsv/")
      FileUtils.cp("#{root}/ext/zsv/ZSV_UPSTREAM", "#{dir}/ext/zsv/")
      File.write("#{dir}/ext/zsv/vendor/zsv/original", 'untouched')
      %w[LICENSE configure src/file include/file].each do |path|
        File.write("#{dir}/archive/zsv/#{path}", path)
      end
      FileUtils.rm_rf("#{dir}/archive/zsv/#{missing}") if missing
      unless system('tar', '-czf', "#{dir}/fixture.tar.gz", '-C', "#{dir}/archive", 'zsv')
        raise 'fixture archive failed'
      end

      write_network_stubs(dir)
      write_executable("#{dir}/bin/ruby", <<~SH)
        #!/bin/sh
        case "$*" in
          *VENDORED_PATHS*) [ "${FAIL_LOOKUP:-0}" = 1 ] && exit 42 ;;
        esac
        exec "#{RbConfig.ruby}" "$@"
      SH
      File.write("#{dir}/bash_env", "enable -n mapfile 2>/dev/null || :\n")
      env = { 'PATH' => "#{dir}/bin:#{ENV.fetch('PATH')}", 'TEST_DIR' => dir,
              'BASH_ENV' => "#{dir}/bash_env", 'FAIL_LOOKUP' => fail_lookup ? '1' : '0' }
      yield dir, env
    end
  end

  def run_vendor(dir, env, ref)
    Open3.capture3(env, 'bash', "#{dir}/.github/scripts/vendor-zsv-ref.sh", ref)
  end

  { 'main' => 'heads/main', 'latest-release' => 'tags/v9.8.7', 'v1.2.3' => 'tags/v1.2.3' }.each do |ref, suffix|
    it "vendors #{ref} with mapfile unavailable" do
      with_vendor_fixture do |dir, env|
        _out, err, status = run_vendor(dir, env, ref)
        expect(status.success?).to be(true), err
        expect(File.read("#{dir}/url")).to eq("https://github.com/liquidaty/zsv/archive/refs/#{suffix}.tar.gz")
        %w[LICENSE configure src/file include/file].each do |path|
          expect(File.read("#{dir}/ext/zsv/vendor/zsv/#{path}")).to eq(path)
        end
        pin = File.readlines("#{dir}/ext/zsv/ZSV_UPSTREAM").grep(/\A(?:version|sha256)=/).join
        expect(File.read("#{dir}/ext/zsv/vendor/zsv/VENDORED_FROM")).to eq(pin)
        expect(File).not_to exist("#{dir}/ext/zsv/vendor/zsv/original")
      end
    end
  end

  it 'fails when a required upstream path is missing' do
    with_vendor_fixture(missing: 'include') do |dir, env|
      _out, err, status = run_vendor(dir, env, 'main')
      expect(status.success?).to be(false)
      expect(err).to include('has no top-level include')
    end
  end

  it 'preserves the existing tree when path discovery fails' do
    with_vendor_fixture(fail_lookup: true) do |dir, env|
      _out, _err, status = run_vendor(dir, env, 'main')
      expect(status.exitstatus).to eq(42)
      expect(File.read("#{dir}/ext/zsv/vendor/zsv/original")).to eq('untouched')
    end
  end
end
