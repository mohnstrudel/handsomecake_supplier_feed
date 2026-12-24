require "rails_helper"

# The words in sight beside the shop's mark (#77, PR 3): a status is text,
# the mark only supports it.
RSpec.describe Admin::ShopLinksHelper, type: :helper do
  let(:read_at) { Time.utc(2026, 12, 18, 9, 30) }

  def entry(prepared: true, shop_id: nil, origin: nil, status: nil)
    Admin::ShopLinks::Entry.new(prepared_product_id: (7 if prepared), origin: origin, shopify_product_id: shop_id, status: status, read_at: (read_at if status))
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

    it "words every dry run the filter knows" do
      expect(described_class::DRY_RUN_WORDS.keys).to eq(Admin::ShopLinks::DRY_RUNS)
    end
  end
end
