require "rails_helper"

# The mail as a whole is in spec/mailers/daily_report_mailer_spec.rb.
RSpec.describe Reports::Daily::Format do
  let(:words) { Object.new.extend(described_class) }

  # #171. A stored report of version 14 has no "missing": it reads as before.
  it "says of a product the shop no longer had when it was last read that alone, with the time" do
    shop = { "origin" => "created", "status" => nil, "read_at" => "2026-12-13T04:30:00Z" }

    expect(words.report_shop(shop.merge("missing" => true), "Europe/Berlin")).to match(/\Ano longer in the shop \(created by the import\), as read .*05:30/)
    expect(words.report_shop(shop.merge("missing" => false), "Europe/Berlin")).to eq("in the shop (created by the import): status not read")
    expect(words.report_shop(shop.merge("status" => "DRAFT"), "Europe/Berlin")).to start_with("in the shop (created by the import): DRAFT, as read ")
  end

  it "says what came of an attempt of the scheduled run and why, and names no reason where none was recorded" do
    failed = { "status" => "failed", "codes" => %w[some_code other_code], "steps" => [ { "step" => "create_product", "status" => "failed" } ] }

    expect(words.report_draft(failed)).to eq("failed; some code; other code; create product failed")
    expect([ words.report_activation(failed), words.report_stock_attempt(failed) ]).to all(eq("failed; some code; other code"))
    expect([ {}, { "codes" => [] } ].flat_map { |none| %i[report_draft report_activation report_stock_attempt].map { |line| words.public_send(line, none.merge("status" => "done")) } }).to all(eq("done"))
  end
end
