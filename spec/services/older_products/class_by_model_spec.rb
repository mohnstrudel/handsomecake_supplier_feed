require "rails_helper"

# What a model's answers make of an older product's class, after its titles
# and its pictures left it open (owner, 2026-12-29, on #165;
# OlderProducts::Classes#by_model, OlderProducts::ModelAnswers): "still
# listed" where everything agrees, and nothing else. Every title is made up.
RSpec.describe OlderProducts::Classes, "by the model" do
  let!(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 29, 10) }
  let(:walk) { catalogue_walks(supplier).last }
  # The listing "Mira" names less of the figure than the shop: near, and no fit.
  let(:mira) { product(1, "Mira Orn") }

  around { |example| travel_to(now) { example.run } }

  before do
    walk
    shop_picture(1, 1, seed: 1)
  end

  def title(name, parts = "1:6 Resin Statue") = "Made-up Saga - #{name} | #{parts} | by Nimbus Studio"
  def product(number, name, parts = "1:6 Resin Statue", **options) = older_product(number, title(name, parts), **options)

  # A card whose picture was read and is none of the shop's; button: whether it can be bought.
  def card(title, seed: nil, button: "add_to_cart", **attributes)
    id = (@id = (@id || 99) + 1)
    catalogue_card(title, id: id, walk: walk, button: button, thumbnail_url: card_picture_url(id), **attributes).tap { |row| card_picture(row, seed: seed || id) }
  end

  def classes(*products, **options) = described_class.new(products.presence || [ mira ], catalogue: OlderProducts::Catalogue.new(supplier), **options)
  def verdict(*products, **options) = classes(*products, **options)[mira.id]
  def answer(...) = verdict(...).then { |found| [ found.klass, found.reason, found.card&.external_id, found.pre_order&.external_id ].compact }

  let(:open) { %w[not_clear near_cards] }
  let(:found) { %w[still_listed same_statue 100] }

  describe "still listed (same_statue)" do
    it "takes the one listing the model takes for the same statue, where it took each other one for another" do
      harbour = card("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      winter = card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira")
      expect(answer).to eq(open)
      model_said(mira, harbour)
      # Not asked about the other one yet.
      expect(answer).to eq(open)
      model_said(mira, winter, "no")
      expect(answer).to eq(found)
      expect(verdict).to have_attributes(by: "code", by_model?: true, by_picture?: false, by_look?: true, by_code?: true, decided?: false)
    end

    it "takes the in-stock listing of a pair, where the model takes both for the statue" do
      stock, pre = card("【IN-STOCK】Nimbus Studio 1:6 Mira"), card("【PRE-ORDER】Nimbus Studio 1:6 Mira")
      model_said(mira, stock)
      model_said(mira, pre)
      expect(answer).to eq([ *found, "101" ])
      expect(verdict.shown_cards.map(&:external_id)).to eq(%w[100 101])
    end

    it "takes the one of several that fit the title" do
      model_said(mira, card("【PRE-ORDER】Nimbus Studio 1:6 Mira Orn"))
      other = card("【PRE-ORDER】Nimbus Studio Mira Orn")
      expect(answer).to eq(%w[not_clear several_cards])
      model_said(mira, other, "no")
      expect(answer).to eq(found)
    end
  end

  describe "a yes that does not count" do
    let!(:harbour) { card("【PRE-ORDER】Nimbus Studio 1:6 Mira") }

    it "counts at 90, without a difference" do
      row = model_said(mira, harbour, likelihood: 90)
      expect(answer).to eq(found)
      row.delete
      row = model_said(mira, harbour, likelihood: 89)
      expect(answer).to eq(open)
      row.delete
      model_said(mira, harbour, likelihood: 99, differences: [ { "aspect" => "base", "detail" => "Another base." } ])
      expect(answer).to eq(open)
    end

    it "is none for a second listing, an unsure answer, a refusal or a listing it was not asked about beside it" do
      winter = card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira")
      model_said(mira, harbour)
      [ [ "yes" ], [ "yes", { likelihood: 60 } ], [ "unsure" ], [ "no", { likelihood: 51 } ], [ nil, { result: "refused" } ], [ nil, { result: "unusable" } ], [ nil, { result: "held_back" } ], [ nil, { result: "unavailable" } ] ].each do |same, said|
        row = model_said(mira, winter, same || "yes", **said.to_h)
        expect(answer).to eq(open), "#{same} #{said}"
        row.delete
      end
      model_said(mira, winter, "no", likelihood: 50)
      expect(answer).to eq(found)
    end

    it "is none where the in-stock listing with the same title is another statue to it" do
      stock = card("【IN-STOCK】Nimbus Studio 1:6 Mira")
      model_said(mira, harbour)
      model_said(mira, stock, "no")
      expect(answer).to eq(open)
    end

    it "is none where the model takes the listing for another product of the shop as well, however sure" do
      tavi = product(2, "Mira Vale")
      shop_picture(2, 1, seed: 2)
      model_said(mira, harbour)
      row = model_said(tavi, harbour, likelihood: 55)
      expect(answer(mira, tavi)).to eq(open)
      row.delete
      model_said(tavi, harbour, "no")
      expect(answer(mira, tavi)).to eq(found)
    end

    it "is none until every other open product the listing may be of by its name was called another statue" do
      twin, other = product(2, "Mira Orn"), product(3, "Tavi")
      [ 2, 3 ].each { |id| shop_picture(id, 1, seed: id) }
      model_said(mira, harbour)
      # Not asked about the twin yet. The listing does not name the third.
      expect(answer(mira, twin, other)).to eq(open)
      [ [ "unsure" ], [ nil, { result: "held_back" } ] ].each do |same, said|
        row = model_said(twin, harbour, same || "yes", **said.to_h)
        expect(answer(mira, twin, other)).to eq(open), "#{same} #{said}"
        row.delete
      end
      row = model_said(twin, harbour, "no")
      expect(answer(mira, twin, other)).to eq(found)
      # Open as well, by a listing of its own.
      card("【PRE-ORDER】Nimbus Studio 1:6 Harbour Tavi")
      expect(classes(mira, twin, other)[other.id].klass).to eq("not_clear")
      expect(answer(mira, twin, other)).to eq(found)
      row.delete

      # One that is decided, or that the import knows the listing of, is no longer open.
      expect(answer(mira, twin, linked: { "999" => twin.id })).to eq(found)
      expect(answer(mira, product(2, "Mira Orn", kept: true))).to eq(found)
      OlderProductDecision.create!(shopify_product_id: twin.id, product_title: twin.title, vendor: twin.vendor, kind: "left_out", decided_by: "anna@example.com")
      expect(answer(mira, twin)).to eq(found)
      # One whose own listing its title gives needs no answer.
      OlderProductDecision.where(shopify_product_id: twin.id).delete_all
      card("【PRE-ORDER】Nimbus Studio 1:6 Mira Vale").tap { |row| model_said(mira, row, "no") }
      expect(answer(mira, product(4, "Mira Vale"))).to eq(found)
    end

    it "is none where the listing shows another product's picture, belongs to one, or fits one" do
      other = product(2, "Vale")
      shop_picture(2, 1, seed: 7)
      model_said(mira, harbour)
      expect(answer(mira, other)).to eq(found)
      print = CardPicture.find_by(external_id: "100")
      before = print.fingerprint
      print.update!(fingerprint: print_of(7).to_s)
      expect(answer(mira, other)).to eq(open)
      print.update!(fingerprint: before)

      expect(answer(mira, other, linked: { "100" => other.id })).to eq(open)
      expect(answer(mira, product(3, "Mira"))).to eq(open)
    end

    it "is none where the product was taken in, with whichever listing: the import knows its listing, and nothing of the model is said of it" do
      model_said(mira, harbour)
      expect(answer).to eq(found)
      [ "999", "100" ].each do |listing|
        expect(answer(linked: { listing => mira.id })).to eq(open)
        expect(verdict(linked: { listing => mira.id })).to have_attributes(open_to_the_model?: false)
        expect(verdict(linked: { listing => mira.id }).model_answer(harbour)).to be_nil
      end
      ModelComparison.delete_all
      model_said(mira, harbour, "no")
      expect(verdict).to have_attributes(others_by_model?: true, shown: [ { "id" => "100", "title" => harbour.title, "model" => "another" } ])
      expect(verdict(linked: { "999" => mira.id })).to have_attributes(others_by_model?: false, shown: [ { "id" => "100", "title" => harbour.title } ])
      # One that follows a listing its pre-order returned as (#170) is that listing; once the catalogue shows it no more, its titles decide, and no model.
      followed = { linked: { "999" => mira.id }, followed: { mira.id => described_class::Followed.new(external_id: "999", at: 1.hour.ago) } }
      expect(answer(**followed)).to eq(open)
      expect(verdict(**followed)).to have_attributes(open_to_the_model?: false, others_by_model?: false)
    end

    it "is none where the listing shows the picture of a product that is compared no more, since its stock was taken over" do
      model_said(mira, harbour)
      shop_picture(9, 1, seed: 100)
      expect(answer).to eq(open)
    end

    it "is none while a picture was not read" do
      [ 2, 3 ].each { |place| shop_picture(1, place, seed: place) }
      model_said(mira, harbour)
      picture = shop_picture(1, 4)
      expect(answer).to eq(open)
      picture.update!(fingerprint: print_of(9).to_s, read_at: now)
      expect(answer).to eq(found)
      CardPicture.delete_all
      expect(answer).to eq(open)
    end

    it "is none where the later walk did not see the listing" do
      model_said(mira, harbour)
      harbour.update!(last_seen_at: 3.days.ago + 5.hours)
      expect(answer).to eq(open)
    end

    it "is none where the listing cannot be bought and an in-stock one that names the figure can" do
      harbour.update!(button: "out_of_stock")
      model_said(mira, harbour)
      expect(answer).to eq(found)
      model_said(mira, card("【IN-STOCK】Nimbus Studio 1:6 Winter Mira Orn"), "no")
      expect(answer).to eq(open)
    end
  end

  describe "titles that speak against it" do
    {
      "a version on the listing" => "【PRE-ORDER】Nimbus Studio 1:6 Mira EX version", "a number on the listing" => "【PRE-ORDER】Nimbus Studio 1:6 Mira 2.0",
      "another size" => "【PRE-ORDER】Nimbus Studio 1:4 Mira", "a size on the listing's title only" => nil, "no size on the listing" => "【PRE-ORDER】Nimbus Studio Mira",
      "a second figure" => "【PRE-ORDER】Nimbus Studio 1:6 Mira & Vale"
    }.each do |what, title|
      it "is no yes beside #{what}" do
        shown = what.start_with?("a size") ? product(1, "Mira Orn", "Resin Statue") : mira
        listing = card(title || "【PRE-ORDER】Nimbus Studio 1:6 Mira")
        model_said(shown, listing)
        expect(classes(shown)[shown.id].klass).to eq("not_clear")
        ModelComparison.delete_all
        listing.update!(title: shown.title.include?("1:6") ? "【PRE-ORDER】Nimbus Studio 1:6 Mira" : "【PRE-ORDER】Nimbus Studio Mira")
        model_said(shown, listing)
        expect(classes(shown)[shown.id].reason).to eq("same_statue")
      end
    end

    # What a model misses, since only a title says it. The words are no word of any list.
    { "the listing" => [ "Mira Orn", "【PRE-ORDER】Nimbus Studio 1:6 Mira %s" ], "the shop's title, beside the name" => [ "Mira Orn | %s", "【PRE-ORDER】Nimbus Studio 1:6 Mira" ],
      "the shop's title, in brackets" => [ "Mira Orn (%s)", "【PRE-ORDER】Nimbus Studio 1:6 Mira" ] }.each do |where, (name, listing)|
      it "is no yes beside a word that stands on #{where} only" do
        shown = product(1, name.sub("%s", "Harbour"))
        row = card(listing.sub("%s", "Harbour"))
        model_said(shown, row)
        expect(classes(shown)[shown.id].klass).to eq("not_clear")
        expect(classes(shown)[shown.id].then { |found| found.one_sided(found.candidates.first) }).to eq(where == "the listing" ? [ %w[harbour], [] ] : [ [], %w[harbour] ])
      end
    end

    it "is no yes where each title has a word of a name the other does not have" do
      double = product(1, "Mira Vale")
      model_said(double, card("【PRE-ORDER】Nimbus Studio 1:6 Mira Orrin"))
      expect(classes(double)[double.id].klass).to eq("not_clear")
    end

    it "is no yes beside the same words in another size" do
      harbour = card("【PRE-ORDER】Nimbus Studio 1:6/1:4 Mira")
      model_said(mira, harbour)
      expect(answer).to eq(found)
      model_said(mira, card("【PRE-ORDER】Nimbus Studio 1:6 Mira"), "no")
      expect(answer).to eq(open)
    end

    it "is no yes for a listing that does not name the figure" do
      model_said(mira, card("【PRE-ORDER】Nimbus Studio 1:6 Myra"))
      expect(verdict.reason).to eq("name_alike")
    end

    it "is no yes for a listing of a studio the vendor was once said to be" do
      model_said(mira, card("【PRE-ORDER】Vale Works 1:6 Mira"))
      %w[known_as taken_back].each { |word| VendorDecision.create!(vendor: "Nimbus Studio", word: word, known_as: ("Vale Works" if word == "known_as"), decided_by: "anna@example.com") }
      expect(verdict.candidates.map(&:external_id)).to eq(%w[100])
      expect(answer).to eq(%w[not_clear studio_unknown])
    end

    it "is no yes for another listing than the one the title fits" do
      allow(self).to receive(:mira).and_return(product(1, "Mira Orn", "1:6 Statue"))
      fits, harbour = card("【PRE-ORDER】Nimbus Studio 1:6 Mira Orn", button: "out_of_stock"), card("【PRE-ORDER】Nimbus Studio 1:6 Mira Orn PVC")
      model_said(mira, fits, "no")
      row = model_said(mira, harbour)
      expect(answer).to eq(open)
      ModelComparison.delete_all
      model_said(mira, harbour, "no")
      model_said(mira, fits)
      expect(answer).to eq(%w[still_listed same_statue 100])
      expect(row).to be_present
    end
  end

  describe "what comes before it" do
    let!(:harbour) { card("【PRE-ORDER】Nimbus Studio 1:6 Mira") }

    it "never changes what the titles or a picture say" do
      fits = card("【PRE-ORDER】Nimbus Studio 1:6 Mira Orn")
      model_said(mira, harbour)
      model_said(mira, fits, "no")
      expect(answer).to eq(%w[still_listed one_card 101])
      ModelComparison.delete_all
      model_said(mira, harbour, "no")
      yes = model_said(mira, fits)
      expect(answer).to eq(%w[still_listed one_card 101])
      yes.delete
      model_said(mira, fits, "no")
      expect(answer).to eq(%w[still_listed one_card 101])
      expect(classes.ids_of_others_by_model).to be_empty
      ModelComparison.delete_all
      fits.delete
      model_said(mira, harbour)
      expect(answer).to eq(found)

      winter = card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira Orn", seed: 1)
      expect(answer).to eq(%w[still_listed same_picture 102])
      model_said(mira, winter, "no")
      # A picture of it on a listing that says a version: the picture's reason stays.
      winter.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Winter Mira Orn EX version")
      expect(answer).to eq(%w[not_clear picture_version])
    end

    it "says nothing where another listing shows the product's picture, though that alone settles nothing" do
      harbour.update!(button: "out_of_stock")
      CardPicture.where(external_id: "100").update_all(fingerprint: print_of(1).to_s)
      expect(answer).to eq(%w[still_listed same_picture 100])
      winter = card("【IN-STOCK】Nimbus Studio 1:6 Winter Mira Orn")
      expect(answer).to eq(open)
      model_said(mira, harbour, "no")
      model_said(mira, winter)
      expect(answer).to eq(open)
    end

    it "never settles a product that has another product's listing, or a title without the form" do
      twin = product(2, "Mira")
      own = product(1, "Mira")
      model_said(own, harbour)
      expect(classes(own, twin)[own.id].reason).to eq("card_for_several")

      formless = older_product(1, "Made-up Saga - Mira | 1:6 Resin Statue")
      model_said(formless, harbour)
      expect(classes(formless)[formless.id].reason).to eq("title_form")
    end

    it "gives way to a person's word, and asks for none about it again" do
      model_said(mira, harbour)
      word = OlderProductDecision.create!(shopify_product_id: mira.id, product_title: mira.title, vendor: mira.vendor, kind: "none", decided_by: "anna@example.com", candidates: [ { "id" => "100", "title" => harbour.title } ])
      expect(answer).to eq(%w[no_longer_listed decided])
      # The word no longer counts: the product is a person's again, not the model's.
      OlderProductDecision.where(id: word.id).update_all(product_title: "Another title")
      expect(answer).to eq(%w[not_clear title_changed])
      expect(verdict).not_to be_open_to_the_model
    end

    it "says nothing without two walks of the catalogue" do
      model_said(mira, harbour)
      CatalogWalk.update_all(completed_at: 60.days.ago)
      expect(answer).to eq(%w[not_clear no_basis])
    end
  end

  describe "another statue" do
    let!(:harbour) { card("【PRE-ORDER】Nimbus Studio 1:6 Mira") }

    it "gives no class, and is a hint where the model says so of every listing" do
      model_said(mira, harbour, "no", differences: [ { "aspect" => "pose", "detail" => "Another pose." } ])
      expect(answer).to eq(open)
      expect(verdict).to be_others_by_model
      expect(classes.ids_of_others_by_model).to eq([ mira.id ])
      expect(classes.counts).to include("no_longer_listed" => 0)

      winter = card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira")
      expect(verdict).not_to be_others_by_model
      model_said(mira, winter, "unsure")
      expect(verdict).not_to be_others_by_model
    end

    it "is no hint where the answer contradicts itself, or nothing stands beside the product" do
      model_said(mira, harbour, "no", likelihood: 51)
      expect(verdict).not_to be_others_by_model
      harbour.delete
      expect(verdict).not_to be_others_by_model
    end
  end

  describe "an answer holds for what was asked" do
    let!(:harbour) { card("【PRE-ORDER】Nimbus Studio 1:6 Mira") }

    before { model_said(mira, harbour) }

    it "lapses with a title, the listing's picture, or one of the product's first three" do
      expect(answer).to eq(found)
      expect(classes(product(1, "Mira Orn", "1:6 Resin Bust"))[mira.id].klass).to eq("not_clear")

      harbour.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Mira Licensed")
      expect(answer).to eq(open)
      harbour.update!(title: "【PRE-ORDER】Nimbus Studio 1:6 Mira")
      expect(answer).to eq(found)

      card_picture(harbour, seed: 60, url: card_picture_url("new"))
      harbour.update!(thumbnail_url: card_picture_url("new"))
      expect(answer).to eq(open)
      harbour.update!(thumbnail_url: card_picture_url(100))

      shop_picture(1, 2, seed: 2)
      expect(answer).to eq(open)
    end

    it "does not lapse with a fourth picture, or with the time" do
      ShopPicture.delete_all
      ModelComparison.delete_all
      1.upto(3) { |place| shop_picture(1, place, seed: place) }
      model_said(mira, harbour)
      shop_picture(1, 4, seed: 4)
      expect(answer).to eq(found)
    end

    it "lapses with the wording, the content rules and the model" do
      { "Ai::Prompts::StatueComparison::VERSION" => "2", "Ai::ContentRules::VERSION" => "other", "Ai::Tasks::CompareStatue::MODEL" => "another" }.each do |name, value|
        expect(answer).to eq(found)
        before = name.constantize
        stub_const(name, value)
        expect(answer).to eq(open), name
        stub_const(name, before)
      end
    end

    it "is a part of what a save compares" do
      winter = card("【PRE-ORDER】Nimbus Studio 1:6 Winter Mira")
      signature = verdict.signature
      model_said(mira, winter, "unsure")
      expect(verdict.signature).not_to eq(signature)
    end
  end
end
