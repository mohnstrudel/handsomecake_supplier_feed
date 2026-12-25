require "rails_helper"

# A variant of a product taken in for its stock loses its pair when a reading
# of the listing no longer shows it; the supplier's row that returns is a new
# one (docs/SHOPIFY.md, "What the supplier says"; #51).
RSpec.describe OlderProducts::PairAgain do
  let(:supplier) { create(:fnc_supplier) }
  # Two variants, by their scale; the page chose both pairs.
  let(:prepared) { taken_in("yagami", supplier: supplier).sole }
  let(:listing) { prepared.supplier_product }
  let(:lost) { variant_of("tavi-small") }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 24, 10, 5)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  before do
    older_products("yagami", supplier: supplier, available: 2)
    Shopify::ReferenceSync.call(client: shopify_client)
    prepared
    @row = lost.prepared_variant.sources.sole.product_variant
    travel(1.minute)
  end

  def again = described_class.new(PreparedProduct.find(prepared.id))
  def call = described_class.call(by: Imports::Automation::BY)

  # The supplier's row goes and one with these values comes: the synchronisation makes such a row anew.
  def returns(**changes)
    attributes = @row.attributes.except("id", "created_at", "updated_at")
    @row.destroy!
    @row = ProductVariant.create!(attributes.merge(changes.stringify_keys))
  end

  it "pairs by code the one variant with the options the pair was confirmed with, under its old key or a new one" do
    expect([ again.lost, call ]).to eq([ [], 0 ])
    returns
    expect(again.lost).to eq([ lost ])
    expect(call).to eq(1)
    expect(lost.prepared_variant.sources.sole).to have_attributes(product_variant: @row, role: "base")
    expect(prepared.decisions.last).to have_attributes(action: "pair_again", decided_by: "scheduled run", details: include("shop_variant" => lost.shopify_variant_id, "listed" => @row.variant_key))
    returns(variant_key: "another-key")
    expect(call).to eq(1)
    expect([ again.lost, lost.prepared_variant.sources.sole.product_variant ]).to eq([ [], @row ])
  end

  it "pairs nothing by code where the options are others, or two variants have them now or had them then" do
    options = @row.options
    returns(options: { "Edition" => "Another" })
    expect([ call, again.free ]).to eq([ 0, [ @row ] ])

    returns(options: options)
    copy = ProductVariant.create!(@row.attributes.except("id", "created_at", "updated_at").merge("variant_key" => "a-copy"))
    expect(call).to eq(0)
    copy.destroy!

    ask = ask_of("yagami")
    small, large = ask.shown["listing"]["variants"].partition { |key, *| key == @row.variant_key }.map(&:sole)
    shown = ask.shown.deep_dup
    ask.update!(shown: shown.merge("listing" => shown["listing"].merge("variants" => [ small, [ large.first, *small.drop(1) ] ])))
    expect(call).to eq(0)
    ask.update!(shown: shown)
    expect(call).to eq(1)
  end

  it "waits while the listing's last reading failed, somebody works on the product, or its row did not return" do
    returns
    listing.update_columns(last_error: { "class" => "Timeout" })
    expect([ call, again.free ]).to eq([ 0, [] ])
    listing.update_columns(last_error: nil)
    allow(Imports::Automation).to receive(:person_at?).and_return(true)
    expect(call).to eq(0)
    allow(Imports::Automation).to receive(:person_at?).and_call_original
    @row.destroy!
    expect(call).to eq(0)
  end

  it "leaves a variant to a person once a person paired it" do
    options = @row.options
    returns(options: { "Edition" => "Another" })
    Imports::Decisions.new(prepared.reload, by: "owner@example.com").pair_again(lost, key: @row.variant_key)
    expect(again.lost).to eq([])
    taken = lost.prepared_variant.sources.sole.product_variant
    expect(taken).to eq(@row)
    returns(options: options)
    expect([ call, again.lost ]).to eq([ 0, [ lost ] ])
  end

  it "refuses a pair that is no pair any more, and a product that is prepared for the shop" do
    decide = ->(key) { Imports::Decisions.new(prepared.reload, by: "owner@example.com").pair_again(lost, key: key) }
    expect { decide.call(@row.variant_key) }.to raise_error(Imports::Error, /paired with the listing already/)
    returns
    other = variant_of("tavi-large").prepared_variant.sources.sole.product_variant
    expect { decide.call(other.variant_key) }.to raise_error(Imports::Error, /still free/)
    prepared.reload.update!(hold: "paused")
    expect { decide.call(@row.variant_key) }.to raise_error(Imports::Error, /not taken in/)
    expect(PreparedVariantSource.where(prepared_variant_id: lost.prepared_variant_id)).to be_empty
  end

  describe "a pair that is wrong" do
    let(:decide) { -> { Imports::Decisions.new(PreparedProduct.find(prepared.id), by: "owner@example.com") } }
    let(:large) { variant_of("tavi-large") }

    def paired_with(variant) = variant.reload.prepared_variant.sources.where(role: "base").sole.product_variant

    it "is released by a person, stays unpaired for code, and is made anew by a person" do
      right = @row
      read_waiting
      take_over(prepared)
      shop.sell("tavi-small", 2)
      travel(1.minute)
      decide.call.release_pair(lost)
      expect(prepared.decisions.last).to have_attributes(action: "release_pair", decided_by: "owner@example.com", details: { "shop_variant" => lost.shopify_variant_id, "listed" => right.variant_key, "options" => right.options })
      expect([ call, again.lost, again.certain(lost), again.free ]).to eq([ 0, [ lost ], nil, [ right ] ])

      # On offer nowhere, and the supplier delivers: a paired variant would be refilled.
      with_env(stock_released) { Imports::Automation::Run.new(workspaces: import_workspaces).call }
      expect(shop.mutations).to be_empty
      expect(Stock::Status.rows.detect { |row| row.sku == "tavi-small" }).to have_attributes(dropped?: true, supplier: have_attributes(kind: :unknown))

      decide.call.pair_again(lost, key: right.variant_key)
      expect(paired_with(lost)).to eq(right)
    end

    it "frees the listing's variant for the one it belongs to" do
      small, big = @row, paired_with(large)
      decide.call.release_pair(lost)
      decide.call.release_pair(large)
      decide.call.pair_again(lost, key: big.variant_key)
      decide.call.release_pair(lost)
      decide.call.pair_again(lost, key: small.variant_key)
      decide.call.pair_again(large, key: big.variant_key)
      expect([ paired_with(lost), paired_with(large) ]).to eq([ small, big ])
    end

    it "is refused where there is none, for another product's variant and for a product that is prepared for the shop" do
      other = stocked_product(skus: %w[someone-else]).shop_variants.sole
      expect { decide.call.release_pair(other) }.to raise_error(Imports::Error, /does not belong/)
      prepared.reload.update!(hold: "paused")
      expect { decide.call.release_pair(lost) }.to raise_error(Imports::Error, /not taken in/)
      prepared.update!(hold: "stock_only")
      decide.call.release_pair(lost)
      expect { decide.call.release_pair(lost) }.to raise_error(Imports::Error, /is not paired/)
      expect(paired_with(other)).to be_present
    end

    it "is taken in anew after the link was removed, and what is confirmed then holds for code again" do
      big = paired_with(large)
      decide.call.release_pair(large)
      decide.call.release_pair(lost)
      decide.call.pair_again(lost, key: big.variant_key)
      decide.call.unlink_shop_product
      travel(1.minute)
      taken_in("yagami", supplier: supplier)
      expect([ paired_with(variant_of("tavi-small")), paired_with(variant_of("tavi-large")) ]).to eq([ @row, big ])
      returns
      expect(call).to eq(1)
    end
  end

  # Q10 of the review: such a variant stayed on offer for good.
  it "is paired by the scheduled run before it asks what is due, so that a listing that sold out goes to 0" do
    read_waiting
    expect(take_over(prepared).saved.size).to eq(1)
    returns
    listing.update_columns(availability: "out_of_stock", last_scraped_at: Time.current)
    travel(1.minute)
    # The spec's clock stands still, and a dry run of the very moment of a decision is outdated.
    allow(described_class).to receive(:call).and_wrap_original { |pairing, **options| pairing.call(**options).tap { travel(1.second) } }
    with_env(stock_released) { Imports::Automation::Run.new(workspaces: import_workspaces).call }
    expect(shop.stock_of("tavi-small")).to eq(0)
    expect(Stock::Status.counts).to include("dropped" => 0)
  end

  describe "on the product's page", type: :request do
    before { sign_in_admin }

    let(:html) { Nokogiri::HTML(response.body) }

    it "offers the free variants of the listing, the certain one chosen, and pairs what a person says" do
      get admin_product_preparation_path(listing)
      expect(html.at_css("#pair-again")).to be_nil
      returns
      get admin_product_preparation_path(listing)
      page = Nokogiri::HTML(response.body)
      form = page.at_css("#pair-again form")
      expect(form.css("option").pluck("value")).to eq([ "", @row.variant_key ])
      expect(form.at_css("option[selected]")["value"]).to eq(@row.variant_key)
      expect(form.css("input, select").pluck("name").compact - %w[authenticity_token]).to eq(%w[shop_variant listed commit])

      post form["action"], params: { shop_variant: lost.id, listed: @row.variant_key }
      expect(lost.prepared_variant.sources.sole.product_variant).to eq(@row)
      follow_redirect!
      expect(response.body).to include("The variant is paired with the listing again.")
      expect(shop.mutations).to be_empty
    end

    it "names the listing's variant beside each of the shop's, and releases the pair a person names" do
      get admin_product_preparation_path(listing)
      expect(html.css("#stock [data-listed]").map { |node| node.text.squish }).to match_array(listing.variants.map { |listed| "paired with: #{[ listed.name, listed.scale ].compact.uniq.join(' · ')}" })
      form = html.css("#release-pair form").detect { |one| one.at_css("input[name='shop_variant']")["value"] == lost.id.to_s }
      post form["action"], params: { shop_variant: lost.id }
      follow_redirect!
      page = Nokogiri::HTML(response.body)
      expect(page.text).to include("The pair is released.")
      expect(page.css("#release-pair form").size).to eq(1)
      expect(page.at_css("#pair-again option[selected]")).to be_nil
      expect(page.at_css("#pair-again").text.squish).to include("Until a variant is paired, its stock stays as it is.")
      expect(shop.mutations).to be_empty
    end

    { "could not be read" => [ { last_error: { "class" => "Timeout" } }, "could not be read the last time", "Nothing needs to be done now." ],
      "is closed" => [ { availability: "discontinued" }, "The listing is closed or gone.", "Nothing needs to be done." ],
      "is gone" => [ { delisted_at: Time.utc(2026, 12, 24), last_error: { "class" => "Http::NotFoundError" } }, "The listing is closed or gone.", "Nothing needs to be done." ] }.each do |name, (changes, why, what)|
      it "asks for nothing where the listing #{name}" do
        @row.destroy!
        listing.update_columns(changes)
        get admin_product_preparation_path(listing)
        expect(html.at_css("#pair-again").text.squish).to include(why, what, "tavi-small")
        expect(html.at_css("#pair-again").text).not_to include("set its stock to 0")
      end
    end

    it "says what to do where the listing has no variant left" do
      @row.destroy!
      get admin_product_preparation_path(listing)
      expect(html.at_css("#pair-again").text.squish).to include("the listing has no free variant to pair it with. If the supplier no longer sells it, set its stock to 0 in Shopify.")
      expect(html.at_css("#pair-again form")).to be_nil
    end
  end
end
