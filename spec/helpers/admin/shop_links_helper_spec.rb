require "rails_helper"

# The words in sight beside the shop's mark (#77, PR 3): a status is text,
# the mark only supports it.
RSpec.describe Admin::ShopLinksHelper, type: :helper do
  let(:read_at) { Time.utc(2026, 12, 18, 9, 30) }

  def entry(prepared: true, shop_id: nil, origin: nil, status: nil, missing: false)
    Admin::ShopLinks::Entry.new(prepared_product_id: (7 if prepared), origin: origin, shopify_product_id: shop_id, status: status, read_at: (read_at if status || missing), missing: missing)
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

  # The ring (#171): always whole, its colour says who is next, and the sign tells the states of a colour apart, also in greyscale.
  describe "the ring" do
    def ring(state) = Nokogiri::HTML5.fragment(helper.render("admin/shared/shop_mark", state: state)).at_css("svg")
    def sign(state) = ring(state).children.select(&:element?).drop(ring(state).at_css(".stroke-tape") ? 2 : 1).map(&:to_html).join

    it "has a state for whatever a row can say, with the colour of who is next" do
      {
        entry(shop_id: 1, origin: "created", status: "ACTIVE") => "active", entry(shop_id: 1, origin: "existing", status: "DRAFT") => "draft",
        entry(shop_id: 1, origin: "existing", status: "ARCHIVED") => "archived", entry(shop_id: 1, origin: "existing") => "unread",
        entry(shop_id: 1, origin: "existing", status: "UNLISTED") => "unlisted", entry(shop_id: 1, origin: "existing", status: "SOMETHING_NEW") => "unread", entry => "none", entry(prepared: false) => "not_prepared",
        entry(shop_id: 1, origin: "created", missing: true) => "gone"
      }.each { |shown, state| expect(helper.shop_state(shown)).to eq(state) }
      Admin::ShopOutlook::KINDS.each { |kind| expect(helper.shop_state(entry, outlook(kind))).to eq(kind) }
      # The shop's status is said before anything else, and a listing that is not prepared has no outlook.
      expect(helper.shop_state(entry(shop_id: 1, origin: "created", status: "ACTIVE"), outlook("waits"))).to eq("active")
      expect(helper.shop_state(entry(prepared: false), outlook("waits"))).to eq("not_prepared")

      expect(described_class::MARKS.keys).to match_array(Admin::ShopOutlook::KINDS + %w[active draft archived unlisted unread gone none not_prepared])
      expect(described_class::MARKS.group_by { |_, (tone, _)| tone }.transform_values { |marks| marks.map(&:first) }).to eq(
        success: %w[active draft unread], info: %w[planned preparing], turn: %w[waits review], error: %w[failed excluded gone], rest: %w[archived unlisted paused joined not_prepared none]
      )
    end

    it "is one whole ring of the same size and thickness in every state, hidden from screen readers, without a style or a reference" do
      rings = described_class::MARKS.keys.to_h { |state| [ state, ring(state) ] }

      expect(rings.values.map { |svg| svg.at_css("circle").to_h }.uniq).to eq([ { "cx" => "12", "cy" => "12", "r" => "8.6", "stroke-width" => "4.2" } ])
      rings.each do |state, svg|
        expect(svg.to_h).to include("data-state" => state, "aria-hidden" => "true", "focusable" => "false", "fill" => "none", "stroke" => "currentColor")
        expect(svg["class"].split).to eq([ "shop-mark", "size-6", "flex-none", described_class::MARK_TONES.fetch(described_class::MARKS.fetch(state).first) ])
        expect(svg.css("[style], image, use, [stroke-dasharray]")).to be_empty
      end
      # Yellow alone is too light on a tile: its ring lies between two edges of ink.
      expect(rings.select { |_, svg| svg.at_css(".stroke-tape") }.keys).to eq(%w[waits review])
      expect(rings["waits"].at_css("circle.stroke-tape").to_h).to include("r" => "8.6", "stroke-width" => "2.4")
    end

    it "tells the states of one colour apart by the sign, and leaves the ring empty only where nothing was done yet" do
      described_class::MARKS.keys.group_by { |state| described_class::MARKS.fetch(state).first }.each do |tone, states|
        signs = (states - %w[none]).map { |state| sign(state) }
        expect(signs.uniq.size).to eq(signs.size), tone.to_s
      end
      expect(described_class::MARKS.keys.select { |state| sign(state).empty? }).to eq(%w[not_prepared none])
      expect(described_class::SIGNS.keys).to match_array(described_class::MARKS.values.filter_map(&:last).uniq)
      expect(ring("active").at_css("path")["d"]).to eq("M8.6 12.3l2.3 2.3 4.5-5")
    end
  end

  # #171
  it "says of a product the shop no longer has that alone, in the word, the sentence and Shop import's row" do
    gone = entry(shop_id: 1, origin: "existing", missing: true)

    expect(helper.shop_word(gone)).to eq("No longer in the shop")
    expect(helper.shop_link_text(gone)).to eq("No longer in the shop: not found when last read, 18 Dec 2026 09:30 UTC, the shop had it before")
    expect(helper.prepared_shop_words(gone, open: true, verdict: "dry_run_blocked")).to eq([ "No longer in the shop" ])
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
