# frozen_string_literal: true
# Copies the screenshots made by spec/system/theme_screenshots_spec.rb
# (raw/<device>-<theme>-<mode>-<label>.png) into the layout VisualCI's
# gallery reads: <out>/<theme>/<label>/<width>-<mode>.png
require "fileutils"

raw, out = ARGV
abort "usage: collect.rb RAW_DIR OUT_DIR" unless raw && out
widths = { "desktop" => 1400, "mobile" => 390 }
count = 0
Dir.glob(File.join(raw, "*.png")).sort.each do |file|
  device, theme, mode, label = File.basename(file, ".png").split("-", 4)
  next unless widths[device] && %w[light dark].include?(mode) && label
  dest = File.join(out, theme, label, "#{widths[device]}-#{mode}.png")
  FileUtils.mkdir_p(File.dirname(dest))
  FileUtils.cp(file, dest)
  count += 1
end
puts "Collected #{count} screenshots into #{out}"
abort "No screenshots found in #{raw}" if count.zero?
