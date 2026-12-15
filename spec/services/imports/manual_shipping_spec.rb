require "rails_helper"

# From 1000 USD on the price rules name neither a price nor a shipping: a
# person sets the price and enters the shipping cost, and the cost per item
# is the purchase price plus that shipping (owner, 2026-12-11, #48).
RSpec.describe "The shipping cost a person enters" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    }
  end
  let(:admin) { "owner@example.com" }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def listing(usd = "1395.00", **changes)
    supplier_listing(**attributes, variants: [ { variant_key: "only", name: "Regular", full_price: BigDecimal(usd) } ], **changes)
  end

  def prepared_at(usd = "1395.00")
    prepared = prepare(listing(usd), random: fixed_random(0)).prepared
    read_shop_references
    prepared
  end

  def decisions(prepared) = Imports::Decisions.new(prepared, by: admin)
  def variant(prepared) = prepared.variants.reload.sole
  def plan(prepared) = Shopify::ProductPlan.call(prepared.reload)
  def blockers(prepared) = plan(prepared).blockers.map(&:code)
  def review_codes(prepared) = codes(prepared.reload.review_reasons)
  def note_codes(prepared) = codes(prepared.reload.notes)
  def supplier_price!(prepared, usd) = prepared.supplier_product.variants.sole.update!(full_price: BigDecimal(usd))
  def pricing_step(prepared) = prepared.steps.reload.find_by(name: "pricing")

  # A person's price and shipping, as the admin interface enters them.
  def price_and_shipping(prepared, price: "3290", shipping: "400")
    decisions(prepared).correct_variant(variant(prepared), price_eur: BigDecimal(price), manual_shipping_cost_eur: BigDecimal(shipping))
    prepare(prepared)
  end

  # Seen on 2026-12-11: a listing of 1395 USD and a price a person set could never be pushed.
  it "gives a variant of 1395 USD with a person's price a cost per item, and nothing blocks its plan any more" do
    prepared = prepared_at("1395.00")
    decisions(prepared).correct_variant(variant(prepared), price_eur: BigDecimal("3290"))
    prepare(prepared)
    expect(blockers(prepared)).to include("cost_missing")

    decisions(prepared).correct_variant(variant(prepared), manual_shipping_cost_eur: BigDecimal("400"))
    prepare(prepared)

    # 1395 / 1.0865 + 30 = 1313.939254...; + 400 = 1713.939254... -> 1713.94
    expect(variant(prepared)).to have_attributes(
      price_status: "manual", price_eur: BigDecimal("3290"), purchase_price_eur: BigDecimal("1313.9393"),
      shipping_cost_eur: BigDecimal("400"), shipping_cost_basis: "manual", cost_per_item_eur: BigDecimal("1713.94")
    )
    expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [])
    expect(plan(prepared)).not_to be_blocked
    expect(plan(prepared).variants.sole).to include("price" => "3290.00", "cost" => "1713.94")
  end

  describe "where the rules name no shipping" do
    it "reports the variant until a person entered one, beside the price it waits for" do
      prepared = prepared_at("1395.00")

      expect(variant(prepared)).to have_attributes(price_status: "manual_required", shipping_cost_eur: nil, shipping_cost_basis: nil, cost_per_item_eur: nil)
      expect(review_codes(prepared)).to eq(%w[manual_price_required shipping_cost_required])
      # #73: on the first run "pricing" comes before the step that names the
      # variant by what distinguishes it, and calls it as the supplier does.
      expect(prepared.review_reasons.last).to eq(
        "code" => "shipping_cost_required", "step" => "pricing",
        "detail" => "Regular: 1395.0 USD at the supplier; from 1000 USD on the price rules name no shipping. " \
                    "Enter the shipping cost in EUR: the cost per item is the purchase price plus it."
      )
      expect(blockers(prepared)).to include("price_missing")
    end

    it "keeps the product in review with a person's price alone, and its plan says what to do" do
      prepared = prepared_at("1395.00")
      decisions(prepared).correct_variant(variant(prepared), price_eur: BigDecimal("3290"))
      prepare(prepared)

      expect(prepared.reload.state).to eq("review")
      expect(review_codes(prepared)).to eq(%w[shipping_cost_required])
      expect(plan(prepared).blockers.map { |problem| [ problem.code, problem.detail ] }).to include([
        "cost_missing",
        "Variant \"Regular / 1:6\" has no cost per item: from 1000 USD on the price rules name no shipping. Enter its shipping cost next to its price on the tab \"Prepared data\"."
      ])
    end

    it "is not a doubt a person can accept: only a shipping settles it" do
      prepared = prepared_at("1395.00")
      decisions(prepared).correct_variant(variant(prepared), price_eur: BigDecimal("3290"))
      prepare(prepared)

      decisions(prepared).finish_review

      expect(Imports::State::ACKNOWLEDGEABLE).not_to include("shipping_cost_required")
      expect(prepared.reload).to have_attributes(state: "review", acknowledged_reasons: [])
      expect(prepared.open_review_reasons.map { |entry| entry["code"] }).to eq(%w[shipping_cost_required])
    end

    it "takes a shipping of 0 as a shipping" do
      prepared = prepared_at("1395.00")
      price_and_shipping(prepared, shipping: "0")

      expect(variant(prepared)).to have_attributes(shipping_cost_eur: BigDecimal("0"), shipping_cost_basis: "manual", cost_per_item_eur: BigDecimal("1313.94"))
      expect(prepared.reload.state).to eq("ready")
    end
  end

  describe "where a tier names the shipping" do
    it "asks for none, and the price is calculated as before" do
      prepared = prepared_at("999.99")

      expect(variant(prepared)).to have_attributes(
        price_status: "calculated", shipping_cost_eur: BigDecimal("350"), shipping_cost_basis: "rules",
        manual_shipping_cost_eur: nil, cost_per_item_eur: BigDecimal("1300.38"), price_eur: BigDecimal("2320")
      )
      expect(review_codes(prepared)).to be_empty
    end

    it "refuses a person's shipping with a sentence, and changes nothing" do
      prepared = prepared_at("999.99")

      expect { decisions(prepared).correct_variant(variant(prepared), manual_shipping_cost_eur: BigDecimal("400")) }
        .to raise_error(Imports::Error, "Regular / 1:6: 999.99 USD at the supplier, and for that the price rules name the shipping. A person enters the shipping cost only from 1000 USD on.")
      expect(variant(prepared)).to have_attributes(manual_shipping_cost_eur: nil, locked_fields: [])
      expect(prepared.decisions.where(action: "correct_variant")).to be_empty
    end

    it "refuses one for a variant without a full price" do
      prepared = prepare(supplier_listing(**attributes, variants: [ { variant_key: "only", name: "Regular", full_price: nil } ])).prepared

      expect { decisions(prepared).correct_variant(variant(prepared), manual_shipping_cost_eur: BigDecimal("400")) }
        .to raise_error(Imports::Error, "Regular / 1:6: the supplier states no full price, so there is no cost a shipping cost could be part of.")
    end
  end

  describe "a decision" do
    it "is logged and locks the shipping as a person's" do
      prepared = prepared_at("1395.00")
      decisions(prepared).correct_variant(variant(prepared), manual_shipping_cost_eur: BigDecimal("400"))

      expect(variant(prepared)).to have_attributes(manual_shipping_cost_eur: BigDecimal("400"), locked_fields: [ "manual_shipping_cost_eur" ])
      expect(variant(prepared).origin_of("manual_shipping_cost_eur")).to eq("manual")
      expect(prepared.decisions.last).to have_attributes(action: "correct_variant", decided_by: admin, details: { "variant" => "only", "fields" => [ "manual_shipping_cost_eur" ] })
    end

    it "refuses a negative amount, a fraction of a cent and a float" do
      prepared = prepared_at("1395.00")
      target = variant(prepared)

      expect { decisions(prepared).correct_variant(target, manual_shipping_cost_eur: BigDecimal("-1")) }.to raise_error(Imports::Error, "Shipping cost: an amount in EUR, 0 or more.")
      expect { decisions(prepared).correct_variant(target, manual_shipping_cost_eur: BigDecimal("400.005")) }.to raise_error(Imports::Error, "Shipping cost: an amount in EUR with at most two decimals.")
      expect { decisions(prepared).correct_variant(target, manual_shipping_cost_eur: 400.0) }.to raise_error(ArgumentError, /must be a BigDecimal, an Integer or nil, not Float/)
      expect(variant(prepared).manual_shipping_cost_eur).to be_nil
    end

    it "is not overwritten by a run, and runs the step once" do
      prepared = prepared_at("1395.00")
      decisions(prepared).correct_variant(variant(prepared), manual_shipping_cost_eur: BigDecimal("400"))

      # #73: "variants" names only the fields it writes (scale, measurements)
      # among a person's locks, so the shipping makes "pricing" alone due.
      expect(prepare(prepared).ran).to eq(%w[pricing])
      expect(variant(prepared)).to have_attributes(manual_shipping_cost_eur: BigDecimal("400"), cost_per_item_eur: BigDecimal("1713.94"))

      expect(prepare(prepared).ran).to be_empty
      expect(variant(prepared)).to have_attributes(manual_shipping_cost_eur: BigDecimal("400"), cost_per_item_eur: BigDecimal("1713.94"))
    end

    it "changed, runs the pricing again, and only it" do
      prepared = prepared_at("1395.00")
      price_and_shipping(prepared)

      decisions(prepared).correct_variant(variant(prepared), manual_shipping_cost_eur: BigDecimal("450.50"))
      expect(prepare(prepared).ran).to eq(%w[pricing])
      expect(variant(prepared)).to have_attributes(shipping_cost_eur: BigDecimal("450.5"), cost_per_item_eur: BigDecimal("1764.44"), price_eur: BigDecimal("3290"))
      expect(prepare(prepared).ran).to be_empty
    end

    it "handed back, is gone with the next run: the cost goes, the reason and the plan's guard come back" do
      prepared = prepared_at("1395.00")
      price_and_shipping(prepared)
      expect(plan(prepared)).not_to be_blocked

      decisions(prepared).unlock("manual_shipping_cost_eur", variant: variant(prepared))
      # The value stays until the step that owns it runs again, like any field handed back.
      expect(variant(prepared)).to have_attributes(manual_shipping_cost_eur: BigDecimal("400"), locked_fields: [ "price_eur" ])
      expect(prepared.decisions.last).to have_attributes(action: "unlock", details: { "field" => "manual_shipping_cost_eur", "variant" => "only" })

      expect(prepare(prepared).ran).to eq(%w[pricing])
      expect(variant(prepared)).to have_attributes(
        manual_shipping_cost_eur: nil, shipping_cost_eur: nil, shipping_cost_basis: nil, cost_per_item_eur: nil, price_eur: BigDecimal("3290"), price_status: "manual"
      )
      expect(variant(prepared).origin_of("manual_shipping_cost_eur")).to be_nil
      expect(review_codes(prepared)).to eq(%w[shipping_cost_required])
      expect(blockers(prepared)).to include("cost_missing")
      expect(prepare(prepared).ran).to be_empty
    end

    it "emptied in the form, is no shipping: the variant waits for one again" do
      prepared = prepared_at("1395.00")
      price_and_shipping(prepared)

      form = Imports::CorrectionForm.for_variant(variant(prepared), "manual_shipping_cost_eur" => "")
      decisions(prepared).correct_variant(variant(prepared), form.attributes)
      prepare(prepared)

      expect(variant(prepared)).to have_attributes(manual_shipping_cost_eur: nil, cost_per_item_eur: nil)
      expect(review_codes(prepared)).to eq(%w[shipping_cost_required])
    end
  end

  describe "when the supplier's price changes" do
    it "moves the cost in both directions and keeps the person's shipping and price" do
      prepared = prepared_at("1395.00")
      price_and_shipping(prepared)

      supplier_price!(prepared, "1495.00")
      prepare(prepared)
      # 1495 / 1.0865 + 30 = 1405.979751...; + 400 -> 1805.98
      expect(variant(prepared)).to have_attributes(
        supplier_price_usd: BigDecimal("1495"), cost_per_item_eur: BigDecimal("1805.98"), shipping_cost_eur: BigDecimal("400"),
        manual_shipping_cost_eur: BigDecimal("400"), price_eur: BigDecimal("3290"), price_status: "manual"
      )

      supplier_price!(prepared, "1295.00")
      prepare(prepared)
      # 1295 / 1.0865 + 30 = 1221.898757...; + 400 -> 1621.90
      expect(variant(prepared)).to have_attributes(cost_per_item_eur: BigDecimal("1621.90"), manual_shipping_cost_eur: BigDecimal("400"), price_eur: BigDecimal("3290"))
      expect(prepared.reload.state).to eq("ready")
    end

    # Decided for #48: under 1000 USD a tier is the owner's rule for the
    # shipping, and this change gives no way to replace it. A person's entry
    # is never overwritten, though: it stays, a note says that it does not
    # count, and it counts again once the price is back at 1000 USD.
    it "falls under 1000 USD: the tier counts, the person's shipping stays and a note says so" do
      prepared = prepared_at("1395.00")
      price_and_shipping(prepared)

      supplier_price!(prepared, "900.00")
      prepare(prepared)
      # 900 / 1.0865 + 30 = 858.347906...; + 350 (the tier) -> 1208.35
      expect(variant(prepared)).to have_attributes(
        shipping_cost_eur: BigDecimal("350"), shipping_cost_basis: "rules", cost_per_item_eur: BigDecimal("1208.35"),
        manual_shipping_cost_eur: BigDecimal("400"), price_eur: BigDecimal("3290"), price_status: "manual"
      )
      expect(variant(prepared).locked_fields).to include("manual_shipping_cost_eur", "price_eur")
      expect(note_codes(prepared)).to eq(%w[manual_shipping_unused])
      expect(prepared.notes.sole["detail"]).to eq(
        "Regular / 1:6: 900.0 USD at the supplier, and for that the price rules name the shipping (350.00 EUR). " \
        "The shipping cost a person entered (400.00 EUR) is kept and counts again from 1000 USD on."
      )
      expect(prepared.state).to eq("ready")

      supplier_price!(prepared, "1100.00")
      prepare(prepared)
      expect(variant(prepared)).to have_attributes(shipping_cost_eur: BigDecimal("400"), shipping_cost_basis: "manual")
      expect(note_codes(prepared)).to be_empty
    end

    it "keeps the calculated price on the tier when a variant without a person's price falls under 1000 USD" do
      prepared = prepared_at("1395.00")
      decisions(prepared).correct_variant(variant(prepared), manual_shipping_cost_eur: BigDecimal("400"))
      prepare(prepared)

      supplier_price!(prepared, "999.99")
      prepare(prepared, random: fixed_random(0))

      # Exactly what a variant of 999.99 USD gets without any entry.
      expect(variant(prepared)).to have_attributes(
        price_status: "calculated", price_eur: BigDecimal("2320"), shipping_cost_eur: BigDecimal("350"), shipping_cost_basis: "rules",
        cost_per_item_eur: BigDecimal("1300.38"), manual_shipping_cost_eur: BigDecimal("400")
      )
    end
  end

  describe "the step's input" do
    # The digest main stored for this variant, from key, basis and the
    # person's price. A variant without a person's shipping keeps it, so
    # that no product is priced again with today's rate after a deploy.
    it "is what it was for a variant without a person's shipping" do
      prepared = prepared_at("1395.00")

      expect(pricing_step(prepared).input_fingerprint).to eq("6658065ba9711b0aad0939169481074353775d7d28b8eded9ff7f95af65b2fdd")
    end

    it "names the person's shipping and nothing the step writes" do
      prepared = prepared_at("1395.00")
      price_and_shipping(prepared)

      expect(pricing_step(prepared).input_fingerprint).to eq(Imports::Fingerprint.digest(
        "variants" => [ { "key" => "only", "basis" => BigDecimal("1395"), "manual" => BigDecimal("3290"), "shipping" => BigDecimal("400") } ]
      ))
    end
  end
end
