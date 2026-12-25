require "rails_helper"

# The mail as a whole is in spec/mailers/daily_report_mailer_spec.rb.
RSpec.describe Reports::Daily::Format do
  let(:words) { Object.new.extend(described_class) }

  it "says what came of an attempt of the scheduled run and why, and names no reason where none was recorded" do
    failed = { "status" => "failed", "codes" => %w[some_code other_code], "steps" => [ { "step" => "create_product", "status" => "failed" } ] }

    expect(words.report_draft(failed)).to eq("failed; some code; other code; create product failed")
    expect([ words.report_activation(failed), words.report_stock_attempt(failed) ]).to all(eq("failed; some code; other code"))
    expect([ {}, { "codes" => [] } ].flat_map { |none| %i[report_draft report_activation report_stock_attempt].map { |line| words.public_send(line, none.merge("status" => "done")) } }).to all(eq("done"))
  end
end
