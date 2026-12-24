require "rails_helper"

# A sentence of the settings page beside what the code does (the review of
# #111, step 5): each example reads the sentence the owner reads, and shows
# the state it speaks of.
RSpec.describe "The sentences of the settings beside the code" do
  def sentence(key) = Admin::SettingsHelper::IN_SHORT.fetch(key)

  describe "the first day of new listings" do
    let(:supplier) { create(:fnc_supplier) }

    before do
      seed_ai_prices
      store_rate
    end

    it "takes no older listing in as new, and still prepares an older one that is in the import" do
      expect(sentence("IMPORT_AUTOMATION_SINCE")).to include("Older listings are not taken in as new, and neither is one whose first picture was over a week old", "Products already in the import are still prepared, whatever their date.",
                                                             "Without a day, nothing new is taken in")
      day = Date.new(2026, 12, 10)
      before_it = Time.utc(2026, 11, 1)
      supplier_listing(supplier: supplier, first_seen_at: before_it)
      in_the_import = Imports::Intake.call(supplier_listing(supplier: supplier, first_seen_at: before_it))
      fresh = supplier_listing(supplier: supplier, first_seen_at: Time.utc(2026, 12, 11))
      supplier_listing(supplier: supplier, first_seen_at: Time.utc(2026, 12, 11), first_picture_at: Time.utc(2026, 12, 1))

      batch = Imports::Automation::Selection.new(since: day, limit: 10).call
      expect(batch).to have_attributes(listings: [ fresh ], prepared: [ in_the_import ])
      expect(Imports::Automation::Selection.new(since: nil, limit: 10).call).to have_attributes(listings: [], prepared: [ in_the_import ])
    end
  end

  describe "the age of a supplier reading" do
    let(:now) { Time.utc(2026, 12, 10, 12) }

    # What the stock rule decides for one variant of a listing read 100 hours ago, where 72 count.
    def decided(availability, available:, purchased: 0)
      product = create(:product, :published, last_scraped_at: now - 100.hours, availability: availability)
      variant = create(:prepared_variant, prepared_product: create(:prepared_product), status: "active")
      variant.sources.create!(product_variant: create(:product_variant, product: product), role: "base")
      supplier = Stock::Supply.new(now: now, max_age: 72.hours).of(variant)
      Stock::Policy.call(purchased: purchased, offered: 2, available: available, supplier: supplier)
    end

    it "fills nothing up and lowers nothing on an older one, while the owner's own units and a closed listing still count" do
      expect(sentence("STOCK_SUPPLIER_MAX_AGE_HOURS")).to include("Older ones fill no stock up and lower none.", "Your own units and closed listings still count.")

      expect(decided("in_stock", available: 0)).to be_leaves
      expect(decided("out_of_stock", available: 2)).to be_leaves
      expect(decided("in_stock", available: 2, purchased: 5)).to have_attributes(target: 5, reason: "own_goods")
      expect(decided("discontinued", available: 2)).to have_attributes(target: 0, reason: "listing_closed")
    end
  end

  describe "the stock writes of a day" do
    let(:supplier) { create(:fnc_supplier) }
    let(:ten) { Time.find_zone("Europe/Berlin").local(2026, 12, 16, 10) }

    before do
      stub_stock_pipeline
      open_stock_shop
    end

    it "do not count a product that only goes to 0, and the limit of the run holds for it" do
      expect(sentence("IMPORT_AUTOMATION_STOCK_PER_DAY")).to include("A product that only goes to 0 does not count here, but the limit per run holds for it too.")
      3.times do |number|
        prepared = travel_to(ten) { kept_product(number, supplier: supplier) }
        supplier_says(prepared, at: ten + 10.minutes, availability: "out_of_stock")
      end

      run = travel_to(ten + 30.minutes) do
        with_env(stock_released.merge("IMPORT_AUTOMATION_STOCK_PER_DAY" => "1", "IMPORT_AUTOMATION_STOCK_PER_RUN" => "2")) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run }
      end

      expect(ScheduledMaintenance.order(:id).map(&:cuts_to_zero)).to eq([ true, true ])
      expect(run.notes.map { |note| note["code"] }).to include("stock_run_limit")
      expect(run.notes.map { |note| note["code"] }).not_to include("stock_day_limit")
      expect(run.number(:stock_waiting)).to eq(1)
    end
  end

  # The advice stands in the sentence, which the list, the setting's page and the password page show unfolded.
  it "name the 1 of the first live run or day at the six limits that have it" do
    advised = FeedSettings::Registry.all.select { |definition| definition.description.match?(/first live (run|day) uses 1/) }

    expect(advised.size).to eq(6)
    advised.each { |definition| expect(sentence(definition.key)).to include("Set it to 1 for the first live #{definition.key.end_with?('PER_RUN') ? 'run' : 'day'}.") }
  end
end
