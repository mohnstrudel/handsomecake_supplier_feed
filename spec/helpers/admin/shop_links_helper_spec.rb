require "rails_helper"

# The words in sight beside the shop's mark (#77, PR 3): a status is text,
# the mark only supports it.
RSpec.describe Admin::ShopLinksHelper, type: :helper do
  let(:read_at) { Time.utc(2026, 12, 18, 9, 30) }

  def entry(prepared: true, shop_id: nil, origin: nil, status: nil)
    Admin::ShopLinks::Entry.new(prepared_product_id: (7 if prepared), origin: origin, shopify_product_id: shop_id, status: status, read_at: (read_at if status))
  end

  def outlook(kind, code = nil, why = nil) = Admin::ShopOutlook::Outlook.new(kind: kind, code: code, why: why)

  # A product that is not in the shop (#158): the word, the line under it, and both as one sentence.
  describe "what happens next with a product that is not in the shop" do
    it "has a word for every kind, and a sentence that says the same as the word and its line" do
      {
        outlook("planned") => [ "Planned", nil, "Not in the shop yet: planned. The scheduled run creates it as a draft by itself" ],
        outlook("planned", "no_dry_run", "no dry run yet") => [ "Planned", "No dry run yet", "Not in the shop yet: planned. The scheduled run goes on by itself (no dry run yet)" ],
        outlook("waits", "dry_run_blocked", "SKU already in the shop") =>
          [ "Ready, waits for you", "SKU already in the shop", "Not in the shop: ready, and it waits for you (SKU already in the shop)" ],
        outlook("waits") => [ "Ready, waits for you", nil, "Not in the shop: ready, and it waits for you" ],
        outlook("review") => [ "In review", nil, "Not in the shop: in review" ],
        outlook("paused") => [ "Paused", nil, "Not in the shop: paused" ],
        outlook("excluded", "not_a_statue") => [ "Excluded", "Not a statue", "Not in the shop: excluded (Not a statue)" ],
        outlook("excluded") => [ "Excluded", nil, "Not in the shop: excluded" ],
        outlook("joined") => [ "Joined", nil, "Not in the shop as a product of its own: joined into another product of the shop" ],
        outlook("preparing") => [ "In preparation", nil, "Not in the shop: in preparation" ],
        outlook("failed") => [ "Failed", nil, "Not in the shop: the preparation failed" ]
      }.each do |found, (word, why, sentence)|
        expect([ helper.shop_word(entry, found), helper.shop_why(found), helper.shop_link_text(entry, found) ]).to eq([ word, why, sentence ])
      end
      expect(described_class::OUTLOOK_WORDS.keys).to match_array(Admin::ShopOutlook::KINDS)
    end

    it "says what it said without an outlook, and of a product in the shop or not prepared whatever it is handed" do
      expect(helper.shop_link_text(entry)).to eq("Not in the shop")
      expect(helper.shop_link_text(entry(prepared: false), outlook("planned"))).to eq("Not in the shop: not prepared yet")
      expect(helper.shop_word(entry(shop_id: 1, origin: "created", status: "ACTIVE"), outlook("planned"))).to eq("Active")
      expect(helper.shop_why(nil)).to be_nil
    end

    it "marks the word that asks a person for something, and no other" do
      Admin::ShopOutlook::KINDS.each do |kind|
        expect(helper.marked_shop_word("Word", outlook(kind))).to eq(kind == "waits" ? '<span><span class="mark-wait">Word</span></span>' : "<span>Word</span>"), kind
      end
      expect(helper.marked_shop_word("Active", nil, aria: { hidden: true })).to eq('<span aria-hidden="true">Active</span>')
    end
  end

  describe "#shop_word" do
    it "names the shop's status, or says that the listing is not in the shop or not prepared" do
      expect(helper.shop_word(entry(shop_id: 1, origin: "created", status: "ACTIVE"))).to eq("Active")
      expect(helper.shop_word(entry(shop_id: 1, origin: "existing", status: "DRAFT"))).to eq("Draft")
      expect(helper.shop_word(entry(shop_id: 1, origin: "existing", status: "ARCHIVED"))).to eq("Archived")
      expect(helper.shop_word(entry(shop_id: 1, origin: "existing", status: "UNLISTED"))).to eq("Unlisted")
      expect(helper.shop_word(entry(shop_id: 1, origin: "existing"))).to eq("In shop")
      expect(helper.shop_word(entry)).to eq("Not in shop")
      expect(helper.shop_word(entry(prepared: false))).to eq("Not prepared")
    end
  end

  describe "#prepared_shop_words" do
    it "names the status, then something open, then what the latest dry run says" do
      expect(helper.prepared_shop_words(entry(shop_id: 1, origin: "created", status: "ACTIVE"), open: false, verdict: nil)).to eq([ "Active" ])
      expect(helper.prepared_shop_words(entry(shop_id: 1, origin: "created", status: "DRAFT"), open: true, verdict: "would_complete"))
        .to eq([ "Draft", "Something open", "Dry run: would add what is missing" ])
      expect(helper.prepared_shop_words(entry(shop_id: 1, origin: "existing"), open: true, verdict: nil)).to eq([ "In shop, status not read", "Something open" ])
      expect(helper.prepared_shop_words(entry, open: false, verdict: "would_create")).to eq([ "Not in shop", "Dry run: would create" ])
      expect(helper.prepared_shop_words(entry, open: false, verdict: "dry_run_blocked")).to eq([ "Not in shop", "Dry run: something in the way" ])
      expect(helper.prepared_shop_words(entry, open: false, verdict: "nothing_to_send")).to eq([ "Not in shop", "Dry run: nothing to send" ])
      # Something open is said of a product in the shop only (Admin::ShopLinks.open_among finds no other).
      expect(helper.prepared_shop_words(entry, open: true, verdict: nil)).to eq([ "Not in shop" ])
    end

    it "says of a product that is not in the shop what happens next and why, then what the dry run says unless the line before said it" do
      stage = outlook("waits", "stage", "Scheduled run: its stage creates none")
      expect(helper.prepared_shop_words(entry, open: false, verdict: "would_create", outlook: stage))
        .to eq([ "Ready, waits for you", "Scheduled run: its stage creates none", "Dry run: would create" ])
      expect(helper.prepared_shop_words(entry, open: false, verdict: "would_create", outlook: outlook("planned"))).to eq([ "Planned", "Dry run: would create" ])
      expect(helper.prepared_shop_words(entry, open: false, verdict: nil, outlook: outlook("planned", "no_dry_run", "no dry run yet"))).to eq([ "Planned", "No dry run yet" ])
      expect(helper.prepared_shop_words(entry, open: false, verdict: "dry_run_blocked", outlook: outlook("waits", "dry_run_blocked", "SKU already in the shop")))
        .to eq([ "Ready, waits for you", "SKU already in the shop" ])
      expect(helper.prepared_shop_words(entry, open: false, verdict: "dry_run_blocked", outlook: outlook("waits", "attempted", "tried once already")))
        .to eq([ "Ready, waits for you", "Tried once already", "Dry run: something in the way" ])
    end

    it "leaves out why a product is excluded: the same row says it under \"Open\"" do
      expect(helper.prepared_shop_words(entry, open: false, verdict: nil, outlook: outlook("excluded", "not_a_statue"))).to eq([ "Excluded" ])
    end

    it "words every dry run the filter knows" do
      expect(described_class::DRY_RUN_WORDS.keys).to eq(Admin::ShopLinks::DRY_RUNS)
    end
  end
end
