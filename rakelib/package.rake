# frozen_string_literal: true

# RubyGems copies the mode of every file into the gem, so a checkout made under umask 077 would
# package files other users cannot read. Git records only the executable bit; the rest is ours.
module ZSVPackage
  module_function

  def normalize_modes(files)
    files.each { |path| File.chmod(File.executable?(path) ? 0o755 : 0o644, path) }
  end
end

namespace :package do
  desc 'Give the files the gem ships the modes they must have in it (0644, 0755 when executable)'
  task :modes do
    ZSVPackage.normalize_modes(GEMSPEC.files)
  end
end
