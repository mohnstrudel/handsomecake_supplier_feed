require "rails_helper"

# What the attempts of the scheduled run have in common; what each of them
# counts for is in its own spec.
RSpec.describe ScheduledAttempt do
  let(:prepared) { create(:prepared_product) }
  let(:run) { ImportRun.create!(stage: "activate", status: "running", trigger: "cli", started_at: Time.current, batch_limit: 1) }

  { ScheduledDraft => {}, ScheduledActivation => {}, ScheduledMaintenance => { lowers: false } }.each do |model, own|
    describe model.name do
      # A minute before and after midnight in Berlin.
      let(:times) { [ Time.utc(2026, 12, 14, 22, 59), Time.utc(2026, 12, 14, 23, 1) ] }
      let(:row) do
        preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: times.first)
        model.create!(prepared_product: prepared, import_run: run, preview: preview, shop_domain: "test-shop.myshopify.com", started_at: times.first, **own)
      end

      it "was begun on one business day and has its outcome on the next where its write went on past midnight" do
        row.finish!(nil, now: times.last)

        expect(times.map { |time| model.today(time).to_a }).to eq([ [ row ], [] ])
        expect(times.map { |time| model.doubtful.on_day(FeedSettings.business_day(time), by: :finished_at).to_a }).to eq([ [], [ row ] ])
      end

      it "is not deleted while its outcome is open either" do
        expect { row.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord, /kept for good/)
        expect(model.open).to eq([ row ])
      end
    end
  end
end
