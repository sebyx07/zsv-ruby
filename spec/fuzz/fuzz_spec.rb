# frozen_string_literal: true

require_relative 'zsv_fuzz'

# The same cases every time: a failure here is a change in behaviour, never luck.
# bin/fuzz explores new ones.
RSpec.describe 'ZSV against CSV on generated input' do
  {
    matches_csv: ["gives CSV's rows for what CSV accepts", 500],
    strict_matches_csv: ['rejects what CSV rejects with liberal_parsing: false, after the same rows', 500],
    sources_agree: ['gives the same rows for every source and buffer_size', 150],
    columns_project: ['gives the selected fields of the same rows with columns:', 500],
    rewind_replays: ['gives the same rows again after #rewind', 500]
  }.each do |property, (description, cases)|
    it description do
      ZSVFuzz.run(1..cases, properties: [property]) # raises a Divergence, whose message is the report
    end
  end

  # The properties prove nothing if a difference went unnoticed
  it 'notices a wrong row and shrinks it to a command' do
    allow(ZSVFuzz::Sources).to receive(:string).and_wrap_original do |original, *args, **options|
      outcome = original.call(*args, **options)
      outcome.with(rows: outcome.rows.reject { |row| row.include?('42') })
    end

    expect { ZSVFuzz.run(1..400, properties: [:matches_csv]) }
      .to raise_error(ZSVFuzz::Divergence, /ZSVFuzz\.check!\("42"\)/)
  end
end
