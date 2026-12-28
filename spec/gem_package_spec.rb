# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'rake'
require 'rubygems/package'
require 'tmpdir'
require 'zlib'

load File.expand_path('../rakelib/package.rake', __dir__)

RSpec.describe 'gem package' do
  let(:root) { File.expand_path('..', __dir__) }
  let(:files) { Gem::Specification.load(File.join(root, 'zsv.gemspec')).files }

  # The files the gem ships, with the modes of a checkout made under umask 077
  def in_private_copy
    Dir.mktmpdir('zsv-gem-spec') do |dir|
      ['zsv.gemspec', *files].each do |path|
        copy = File.join(dir, path)
        FileUtils.mkdir_p(File.dirname(copy))
        FileUtils.cp(File.join(root, path), copy)
        File.chmod(File.executable?(File.join(root, path)) ? 0o700 : 0o600, copy)
      end
      Dir.chdir(dir) { yield dir }
    end
  end

  it 'normalises the modes in every task that builds a gem' do
    tasks, status = Open3.capture2(RbConfig.ruby, '-S', 'rake', '--prereqs', chdir: root)
    expect(status).to be_success
    prerequisites = tasks.split(/^rake /).to_h { |task| [task.lines.first&.chomp, task.lines.drop(1).map(&:strip)] }
    native = prerequisites.select { |task, _| task.to_s.start_with?('gem:native:') }

    expect(prerequisites.fetch('build')).to include('package:modes')
    expect(native).not_to be_empty
    expect(native.values).to all(include('package:modes'))
  end

  it 'builds without warnings, with the same file modes whatever the umask of the checkout' do
    in_private_copy do
      ZSVPackage.normalize_modes(files)
      output, status = Open3.capture2e('gem', 'build', 'zsv.gemspec', '--output', 'zsv.gem')
      expect(status.success?).to be(true), output
      expect(output).not_to include('WARNING:')

      modes = {}
      Gem::Package::TarReader.new(File.open('zsv.gem', 'rb')) do |gem|
        gem.seek('data.tar.gz') do |data|
          Gem::Package::TarReader.new(Zlib::GzipReader.new(data)).each do |entry|
            modes[entry.full_name] = entry.header.mode & 0o777
          end
        end
      end
      expect(modes.keys).to match_array(files)
      expect(modes.reject { |_, mode| mode == 0o644 }).to eq('ext/zsv/vendor/zsv/configure' => 0o755)
    end
  end
end
