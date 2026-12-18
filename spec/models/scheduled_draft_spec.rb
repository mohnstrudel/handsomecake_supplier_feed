require "rails_helper"

# The scheduled run's one attempt per product to create a draft (#28).
RSpec.describe ScheduledDraft do
  let(:prepared) { create(:prepared_product) }
  let(:run) { ImportRun.create!(stage: "drafts", status: "running", trigger: "cli", started_at: Time.current, batch_limit: 1) }
  let(:preview) { prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: Time.current) }

  def attempt(**attributes) = described_class.create!({ prepared_product: prepared, import_run: run, preview: preview, shop_domain: "test-shop.myshopify.com", started_at: Time.current }.merge(attributes))
  def refused(&block) = expect { described_class.transaction(requires_new: true, &block) }

  it "is open until its outcome is written, once, and is never changed or deleted afterwards" do
    row = attempt
    expect(row).to be_open
    expect(described_class.open).to eq([ row ])

    row.finish!(nil)
    expect(row.reload).to have_attributes(status: "unknown", shop_push_id: nil)
    expect(row.finished_at).to be_present
    expect { row.update!(status: "done") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { row.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { prepared.destroy }.to raise_error(ActiveRecord::DeleteRestrictionError)
  end

  it "takes the status of the write it made" do
    write = prepared.shop_pushes.create!(dry_run: false, status: "incomplete", action: "create", started_by: Imports::Automation::BY, finished_at: Time.current)
    row = attempt
    row.finish!(write)
    expect(row.reload).to have_attributes(status: "incomplete", shop_push_id: write.id)
  end

  it "is failed where the write raised or the shop's client met an error, whatever the push says (#88)" do
    write = prepared.shop_pushes.create!(dry_run: false, status: "incomplete", action: "create", started_by: Imports::Automation::BY, finished_at: Time.current)
    row = attempt
    row.finish!(write, failed: true)
    expect(row.reload).to have_attributes(status: "failed", shop_push_id: write.id)
    expect(described_class.doubtful).to eq([ row ])
  end

  it "stays unknown without a push, also where the write raised" do
    row = attempt
    row.finish!(nil, failed: true)
    expect(row.reload.status).to eq("unknown")
  end

  it "is checked by the database: one per product and per dry run, a known status, an outcome with its time" do
    attempt
    refused { attempt }.to raise_error(ActiveRecord::RecordNotUnique)
    # A second attempt for the product, on a dry run of its own, is refused as well.
    later = prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: Time.current)
    refused { attempt(preview: later) }.to raise_error(ActiveRecord::RecordNotUnique, /index_scheduled_drafts_on_prepared_product_id/)
    other = create(:prepared_product)
    refused { attempt(prepared_product: other) }.to raise_error(ActiveRecord::RecordNotUnique)
    second = other.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: Time.current)
    row = attempt(prepared_product: other, preview: second)
    refused { described_class.where(id: row.id).update_all(status: "done") }.to raise_error(ActiveRecord::StatementInvalid, /scheduled_drafts_finished_with_an_outcome/)
    refused { described_class.where(id: row.id).update_all(status: "skipped", finished_at: Time.current) }.to raise_error(ActiveRecord::StatementInvalid, /scheduled_drafts_status_known/)
  end

  # The limit of a business day counts from midnight in Berlin, in winter and in summer time.
  it "counts the attempts of a business day in the business time zone" do
    { Time.utc(2026, 12, 15, 10) => [ Time.utc(2026, 12, 14, 22, 59), Time.utc(2026, 12, 14, 23, 1) ],
      Time.utc(2027, 7, 1, 10) => [ Time.utc(2027, 6, 30, 21, 59), Time.utc(2027, 6, 30, 22, 1) ] }.each do |now, (before, after)|
      described_class.delete_all
      [ before, after ].each_with_index do |at, index|
        product = create(:prepared_product)
        push = product.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: at)
        described_class.create!(prepared_product: product, import_run: run, preview: push, shop_domain: "test-shop.myshopify.com", started_at: at,
                                status: index.zero? ? "failed" : nil, finished_at: index.zero? ? at : nil)
      end

      expect(described_class.today(now).pluck(:started_at)).to eq([ after ])
      expect(described_class.doubtful.on_day(FeedSettings.business_day(now), by: :finished_at)).to be_empty
      expect(described_class.doubtful.on_day(FeedSettings.business_day(before), by: :finished_at).count).to eq(1)
    end
  end
end
