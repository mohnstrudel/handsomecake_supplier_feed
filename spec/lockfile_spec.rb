require "rails_helper"

# Heroku installs the gems in frozen mode and refuses a lockfile it would
# have to complete. A gem that was added while it was already installed on
# the machine gets no checksum, and the deploy fails on that line
# (2026-12-10, "csv"). `bundle lock --add-checksums` writes them.
RSpec.describe "Gemfile.lock" do
  it "has a checksum for every gem, so that it installs in frozen mode" do
    section = Rails.root.join("Gemfile.lock").read[/^CHECKSUMS\n(.*?)(?:\n\n|\z)/m, 1]

    expect(section).to be_present
    expect(section.lines.map(&:strip).reject { |line| line.include?(" sha256=") }).to eq([])
  end
end
