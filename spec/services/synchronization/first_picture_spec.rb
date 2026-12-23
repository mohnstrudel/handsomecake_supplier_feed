require "rails_helper"

# products.first_picture_at (#114): where it is written, that it only moves
# earlier, that it is no change, and what follows for published_at.
RSpec.describe Synchronization::FirstPicture do
  let(:now) { Time.utc(2026, 12, 4, 9) }
  let(:supplier) { create(:fnc_supplier) }
  let(:card_time) { Time.utc(2026, 11, 30, 13, 56, 31) }
  let(:gallery_time) { Time.utc(2026, 11, 30, 13, 56, 14) }

  around { |example| travel_to(now) { example.run } }

  def address(external_id, time, size: "698x707") = "https://cdn11.bigcommerce.com/s-x/images/stencil/#{size}/products/#{external_id}/1/a__1.#{time.to_i}.jpg?c=2"

  def scan!
    stub_fnc_robots
    Synchronization::Runner.new(supplier, mode: "initial", trigger: "spec", options: { detail_limit: 0, pages: 1 }).call
  end

  def card(external_id, time) = stub_request(:get, fnc_catalog_url(1)).to_return(
    status: 200, body: fnc_catalog_html([ external_id ]).sub(%r{src="[^"]+"}, %(src="#{address(external_id, time) if time}")), headers: { "Content-Type" => "text/html" }
  )

  def messmer(**attributes)
    create(:product, supplier: supplier, external_id: fnc_id("messmer"), source_url: fnc_url("messmer"), first_seen_at: now - 1.hour, **attributes)
  end

  def save(product, data = parse_fnc_product("messmer")) = Synchronization::ProductPersister.new(product, data).save!

  describe "the catalog scan" do
    it "dates a new listing by its card's picture, and leaves one without a readable time without a date" do
      stub_fnc_catalog
      scan!

      expect(supplier.products.find_by!(external_id: "21632").first_picture_at).to eq(Time.utc(2026, 12, 3, 12, 16, 39))
      expect(supplier.products.where(first_picture_at: nil)).to be_empty

      stub_fnc_catalog_pages([ [ 110 ] ])
      scan!
      expect(supplier.products.find_by!(external_id: "110").first_picture_at).to be_nil
    end

    it "dates a known listing seen again, moves the date earlier only, and records no change" do
      product = create(:product, :published, supplier: supplier, external_id: "110", source_url: "#{FncHelpers::FNC_BASE}/product-110/", original_title: "Product 110",
                                             published_at: now - 1.day, content_changed_at: now - 1.day)
      seen = lambda do |time|
        card("110", time)
        scan!
        product.reload.first_picture_at
      end

      expect(seen.call(nil)).to be_nil
      expect(seen.call(now - 5.days)).to eq(now - 5.days)
      expect(seen.call(now - 1.day)).to eq(now - 5.days)
      expect(seen.call(nil)).to eq(now - 5.days)
      expect(seen.call(now - 6.days)).to eq(now - 6.days)
      expect(product).to have_attributes(published_at: now - 1.day, content_changed_at: now - 1.day)
      expect(product.changes_log).to be_empty
    end
  end

  describe "the product page" do
    it "takes the earliest of the card's and the gallery's pictures" do
      product = messmer(first_picture_at: card_time)
      save(product)
      expect(product.reload.first_picture_at).to eq(gallery_time)

      older_card = create(:product, supplier: supplier, external_id: "21578", first_seen_at: now - 1.hour, thumbnail_url: address("21578", gallery_time - 1.day))
      save(older_card, parse_fnc_product("messmer").tap { |data| data.images.clear })
      expect(older_card.reload.first_picture_at).to eq(gallery_time - 1.day)
    end

    it "never moves it later, and a date alone is no change of the product" do
      product = messmer
      save(product)
      before = product.reload.slice(:content_changed_at, :content_hash, :published_at)
      product.update_columns(first_picture_at: gallery_time - 3.days)

      expect(save(product).outcome).to eq(:unchanged)
      expect(product.reload.first_picture_at).to eq(gallery_time - 3.days)

      product.update_columns(first_picture_at: nil)
      travel(1.hour)
      expect(save(product).outcome).to eq(:unchanged)
      expect(product.reload.first_picture_at).to eq(gallery_time)
      expect(product.slice(:content_changed_at, :content_hash, :published_at)).to eq(before)
      expect(product.changes_log.pluck(:change_type)).to eq([ "created" ])
    end

    it "is no part of the content state" do
      product = messmer
      state = -> { Synchronization::ContentState.digest(Synchronization::ContentState.from_product(product.reload)) }

      expect { product.update_columns(first_picture_at: now) }.not_to change(&state)
    end
  end

  describe "the first publication" do
    # The gallery's first picture is of 30 November.
    it "is now for a listing that is new at first sight, up to exactly seven days" do
      [ now - 1.hour, gallery_time + 7.days ].each do |seen|
        product = messmer(first_seen_at: seen)
        save(product)
        expect(product.reload).to have_attributes(published_at: now, content_changed_at: now, first_picture_at: gallery_time)
        product.destroy!
      end
    end

    it "is the first picture's date for a listing that is old at first sight, which is still delivered as a change" do
      product = messmer(first_seen_at: gallery_time + 7.days + 1.second)

      expect(save(product).outcome).to eq(:created)
      expect(product.reload).to have_attributes(published_at: gallery_time, content_changed_at: now)
      expect(product.changes_log.sole).to have_attributes(change_type: "created", detected_at: now)
    end

    it "is now where no address says a time, however long the listing was known, and never changes afterwards" do
      undated = parse_fnc_product("messmer")
      undated.images.each { |image| described_class::ADDRESSES.each { |name| image.public_send(:"#{name}=", "https://cdn11.bigcommerce.com/a.jpg") } }
      product = messmer(first_seen_at: now + 30.days)
      save(product, undated)
      expect(product.reload).to have_attributes(published_at: now, first_picture_at: nil)

      travel(1.day)
      save(product)
      expect(product.reload).to have_attributes(published_at: now, first_picture_at: gallery_time)
      expect(product).to be_old_at_first_sight
    end
  end

  describe "a listing merged from two rows" do
    it "keeps the earlier date where a scan folds a row known by its URL into the one with the ID" do
      { [ now - 9.days, now - 2.days ] => now - 9.days, [ now - 2.days, now - 9.days ] => now - 9.days, [ nil, now - 3.days ] => now - 3.days,
        [ now - 3.days, nil ] => now - 3.days, [ nil, nil ] => nil }.each do |(kept, folded), expected|
        product = messmer(source_url: "#{FncHelpers::FNC_BASE}/old-slug/", first_picture_at: kept)
        create(:product, supplier: supplier, external_id: nil, source_url: fnc_url("messmer"), first_picture_at: folded)

        Synchronization::ProductIdentity.new(supplier).find_or_create(external_id: fnc_id("messmer"), url: fnc_url("messmer"))

        expect(product.reload.first_picture_at).to eq(expected), [ kept, folded ].inspect
        expect(supplier.products.count).to eq(1)
        product.destroy!
      end
    end

    it "keeps the earlier date where the page shows that a row known by its URL is a listing with an ID" do
      old_url = "#{FncHelpers::FNC_BASE}/messmer-old-slug/"
      product = messmer(first_picture_at: now - 1.day)
      stub = create(:product, supplier: supplier, external_id: nil, source_url: old_url, first_picture_at: now - 20.days)
      stub_fnc_robots
      stub_fnc_product("messmer")
      stub_request(:get, old_url).to_return(status: 200, body: fnc_fixture("messmer.html"), headers: { "Content-Type" => "text/html" })

      result = Synchronization::ProductSync.new(supplier: supplier).call(stub)

      expect(result.product).to eq(product)
      expect(product.reload.first_picture_at).to eq(now - 20.days)
    end
  end

  describe ".note" do
    it "compares in the database: a row loaded before another process dated it does not move the date later" do
      product = messmer
      stale = Product.find(product.id)

      expect(described_class.note(product, now - 5.days)).to be(true)
      expect(described_class.note(stale, now - 1.day)).to be(false)
      expect(described_class.note(stale, nil)).to be(false)
      expect(product.reload.first_picture_at).to eq(now - 5.days)
    end
  end

  describe ".backfill" do
    it "dates the listings from their stored addresses, without a request, a change or a touched time, and may be repeated" do
      by_card = create(:product, :published, supplier: supplier, external_id: "201", thumbnail_url: address("201", now - 3.days), first_seen_at: now - 2.days)
      by_gallery = create(:product, :published, supplier: supplier, external_id: "202", thumbnail_url: address("202", now - 3.days), first_seen_at: now - 2.days, published_at: now - 2.days)
      described_class::ADDRESSES.each_with_index do |name, index|
        create(:product_image, product: by_gallery, position: index, name => address("202", now - 10.days - index.days))
      end
      undated = create(:product, supplier: supplier, external_id: "203", thumbnail_url: "https://cdn11.bigcommerce.com/a.jpg")
      others = create(:product, supplier: supplier, external_id: "204", thumbnail_url: address("205", now - 3.days))
      earlier = create(:product, supplier: supplier, external_id: "206", thumbnail_url: address("206", now - 3.days), first_picture_at: now - 4.days)
      without_id = create(:product, supplier: supplier, external_id: nil, thumbnail_url: address("207", now - 3.days))
      rows = -> { Product.order(:id).map { |product| product.attributes.except("first_picture_at") } }
      before = rows.call

      travel(1.hour)
      result = described_class.backfill

      expect(result).to have_attributes(listings: 6, dated: 3, undated: 3, written: 2, old_at_first_sight: 1)
      expect(by_card.reload.first_picture_at).to eq(now - 3.days)
      expect(by_gallery.reload.first_picture_at).to eq(now - 13.days)
      expect(earlier.reload.first_picture_at).to eq(now - 4.days)
      expect([ undated, others, without_id ].map { |product| product.reload.first_picture_at }).to eq([ nil, nil, nil ])
      expect(rows.call).to eq(before)
      expect(ProductChange.count).to eq(0)
      expect(described_class.backfill).to have_attributes(dated: 3, written: 0)
      expect(a_request(:any, //)).not_to have_been_made
    end

    # The deploy adds the column and the task fills it: neither is a reason to prepare a product again.
    it "makes nothing due that is prepared: no step reads the date" do
      travel_to(Time.utc(2026, 12, 15, 9)) # the model prices of the specs hold from 7 December
      seed_ai_prices
      store_rate
      create(:franchise, name: "Elden Ring")
      stub_openai_pipeline
      listing = supplier_listing(
        supplier: supplier, external_id: "301", original_title: "Elden Ring Statue", franchise: "Elden Ring", studio: "Studio One", release_date: Date.new(2027, 6, 30),
        release_date_precision: "day", thumbnail_url: address("301", now - 90.days), first_seen_at: now
      )
      prepared = prepare(listing).prepared
      expect(prepared).to be_ready
      due = -> { Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil).due_step }
      expect(due.call).to be_nil
      steps = prepared.steps.order(:id).map(&:attributes)

      described_class.backfill

      expect(listing.reload).to be_old_at_first_sight
      expect(due.call).to be_nil
      expect(Imports::Automation::Selection.new(since: Date.new(2026, 12, 1), limit: 10).call).to have_attributes(prepared: [], listings: [])
      expect(prepared.steps.order(:id).map(&:attributes)).to eq(steps)
    end
  end
end
