# frozen_string_literal: true

require 'open3'
require 'tmpdir'

RSpec.describe 'gem package' do
  it 'builds without warnings' do
    Dir.mktmpdir('zsv-gem-spec') do |dir|
      output, status = Open3.capture2e('gem', 'build', 'zsv.gemspec', '--output', File.join(dir, 'zsv.gem'))
      expect(status.success?).to be(true), output
      expect(output).not_to include('WARNING:')
    end
  end
end
