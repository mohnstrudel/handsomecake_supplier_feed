require "rails_helper"

# The scheduled run's attempt to write the stock of a product (#30), and
# what its outcome says when the write raised or the shop's client erred (#88).
RSpec.describe ScheduledMaintenance do
  let(:prepared) { create(:prepared_product) }
  let(:row) { stock_attempt(prepared, status: nil) }

  def write(status) = prepared.shop_pushes.create!(dry_run: false, status: status, action: "maintain", started_by: Imports::Automation::BY, finished_at: Time.current)

  it "takes the status of the write it made" do
    push = write("incomplete")
    row.finish!(push)
    expect(row.reload).to have_attributes(status: "incomplete", shop_push_id: push.id)
    expect(row).not_to be_doubt
  end

  it "is failed where the write raised or the shop's client met an error, whatever the push says, and counts among the day's doubts" do
    push = write("done")
    row.finish!(push, failed: true)
    expect(row.reload).to have_attributes(status: "failed", shop_push_id: push.id)
    expect(row).to be_doubt
    expect(described_class.doubts_on(FeedSettings.business_day(Time.current))).to eq(1)
  end

  it "stays unknown without a push, also where the write raised" do
    row.finish!(nil, failed: true)
    expect(row.reload.status).to eq("unknown")
  end
end
