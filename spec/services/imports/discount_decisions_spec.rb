require "rails_helper"

# A discount a person enters for a variant of the shop (owner, 2026-12-10;
# docs/SHOPIFY.md, "Discounts"): a decision like any other, logged, under
# the product's lock. Nothing is sent to the shop: the maintenance run
# writes it.
RSpec.describe Imports::Decisions, "discounts" do
  let(:by) { "owner@example.com" }
  let(:prepared) { stocked_product(origin: "created", managed: true).tap { |product| product.variants.sole.update_columns(price_eur: BigDecimal("1520.00")) } }
  let(:variant) { prepared.shop_variants.sole }

  def decisions(product = prepared) = described_class.new(product, by: by)
  def discount = variant.discounts.sole
  def written(row) = row.update!(regular_price_eur: BigDecimal("1520"), sale_price_eur: row.amount_eur.then { |amount| BigDecimal("1520") - amount }, written_at: Time.current, written_run_id: SecureRandom.uuid)

  describe "entering one" do
    it "records the amount and the last day, and logs both as text" do
      expect(decisions.set_discount(variant, amount: "49,90", ends_on: (FeedSettings.business_day + 10).iso8601)).to be(true)

      expect(discount).to have_attributes(amount_eur: BigDecimal("49.90"), ends_on: FeedSettings.business_day + 10, entered_by: by, written_at: nil, closed_at: nil)
      expect(prepared.decisions.sole).to have_attributes(action: "set_discount", decided_by: by)
      expect(prepared.decisions.sole.details).to eq(
        "discount" => discount.id, "shop_variant" => variant.shopify_variant_id, "amount" => "49.90", "ends_on" => (FeedSettings.business_day + 10).iso8601
      )
    end

    it "takes a BigDecimal, an Integer or a text, and no last day" do
      decisions.set_discount(variant, amount: 50)
      expect(discount).to have_attributes(amount_eur: BigDecimal("50"), ends_on: nil)

      decisions.set_discount(variant, amount: BigDecimal("60.5"), ends_on: "")
      expect(discount.amount_eur).to eq(BigDecimal("60.50"))
    end

    it "changes nothing of the prepared product: the amount stands beside the price" do
      expect { decisions.set_discount(variant, amount: 50) }.not_to(change { prepared.variants.sole.reload.attributes })
    end

    it "is refused for 0, three decimals, a Float, a text that is no amount, and a last day in the past" do
      [ 0, "0", "-5", BigDecimal("49.999"), "49.999", "fifty", "1.000,00" ].each do |amount|
        expect { decisions.set_discount(variant, amount: amount) }.to raise_error(Imports::Error), "amount #{amount.inspect}"
      end
      expect { decisions.set_discount(variant, amount: 49.9) }.to raise_error(ArgumentError, /not Float/)
      expect { decisions.set_discount(variant, amount: 50, ends_on: (FeedSettings.business_day - 1).iso8601) }.to raise_error(Imports::Error, /today or later/)
      expect { decisions.set_discount(variant, amount: 50, ends_on: "next week") }.to raise_error(Imports::Error, /not a date/)
      expect(Discount.count).to eq(0)
      expect(prepared.decisions).to be_empty
    end

    # The owner's day: in the first hour of a Berlin day, yesterday by UTC is today.
    it "may last until today in the owner's time zone" do
      travel_to(Time.utc(2026, 12, 20, 23, 30)) do
        expect(decisions.set_discount(variant, amount: 50, ends_on: "2026-12-21")).to be(true)
        expect { decisions.set_discount(variant, amount: 50, ends_on: "2026-12-20") }.to raise_error(Imports::Error, /today or later/)
      end
    end

    it "is refused where it is not below the prepared price of a product the import created" do
      expect { decisions.set_discount(variant, amount: "1520") }.to raise_error(Imports::Error, /a discount of 1520.00 EUR is too large, because the price is 1520.00/)
      expect(decisions.set_discount(variant, amount: "1519.99")).to be(true)
    end

    it "is checked against the regular price a run recorded once one wrote it" do
      decisions.set_discount(variant, amount: 50)
      written(discount)
      prepared.variants.sole.update_columns(price_eur: BigDecimal("2000.00"))

      expect { decisions.set_discount(variant, amount: 1600) }.to raise_error(Imports::Error, /too large, because the price is 1520.00 EUR/)
    end

    it "is left to the run for a product the shop had: its regular price is the shop's when the discount starts" do
      had = stocked_product(skus: [ "other-statue" ])

      expect(decisions(had).set_discount(had.shop_variants.sole, amount: 5000)).to be(true)
    end

    it "is of a variant of this product" do
      other = stocked_product(skus: [ "other-statue" ])
      expect { decisions.set_discount(other.shop_variants.sole, amount: 50) }.to raise_error(ArgumentError)
      expect(Discount.count).to eq(0)
    end
  end

  describe "changing one" do
    it "changes the open discount in place and logs before and after; the same again logs nothing" do
      decisions.set_discount(variant, amount: 50)
      expect(decisions.set_discount(variant, amount: "70", ends_on: (FeedSettings.business_day + 3).iso8601)).to be(true)

      expect(discount).to have_attributes(amount_eur: BigDecimal("70"), ends_on: FeedSettings.business_day + 3)
      expect(prepared.decisions.order(:id).last.details).to eq(
        "discount" => discount.id, "shop_variant" => variant.shopify_variant_id, "amount_before" => "50.00", "amount" => "70.00", "ends_on" => (FeedSettings.business_day + 3).iso8601
      )
      expect(decisions.set_discount(variant, amount: BigDecimal("70.00"), ends_on: FeedSettings.business_day + 3)).to be(false)
      expect(prepared.decisions.count).to eq(2)
    end

    it "wants a discount again that a person took back while the shop still has it" do
      decisions.set_discount(variant, amount: 50)
      written(discount)
      decisions.end_discount(variant)

      expect(decisions.set_discount(variant, amount: 50)).to be(true)
      expect(discount).to have_attributes(ended_at: nil, ended_by: nil, closed_at: nil, amount_eur: BigDecimal("50"))
      expect(prepared.decisions.order(:id).last.details).to include("amount_before" => "50.00", "ended_before" => be_present)
    end
  end

  describe "ending one" do
    it "closes a discount no run wrote at once: nothing of it is in the shop" do
      decisions.set_discount(variant, amount: 50)

      expect(decisions.end_discount(variant)).to be(true)
      expect(discount).to have_attributes(ended_by: by, ended_at: be_present, closed_at: be_present, closed_run_id: nil)
      expect(discount.state(FeedSettings.business_day)).to eq("closed")
      expect(prepared.decisions.order(:id).last.details).to include("amount" => "50.00", "closed" => true)
    end

    it "leaves one a run wrote open until a maintenance run put the price back" do
      decisions.set_discount(variant, amount: 50)
      written(discount)

      decisions.end_discount(variant)

      expect(discount).to have_attributes(ended_by: by, closed_at: nil)
      expect(discount.state(FeedSettings.business_day)).to eq("over_in_shop")
      expect(discount.run_due?(FeedSettings.business_day)).to be(true)
      expect(decisions.end_discount(variant)).to be(false)
    end

    # No run can put a price back that is nowhere (#16, review).
    it "closes one a run wrote where the shop no longer has the product, also one that was ended before" do
      decisions.set_discount(variant, amount: 50)
      written(discount)
      decisions.end_discount(variant)
      ended_at = discount.ended_at
      link = prepared.shop_product
      prepared.shop_pushes.create!(dry_run: true, status: "blocked", action: "maintain", started_by: by, shopify_product_id: link.shopify_product_id,
                                   problems: [ { "code" => "shop_product_missing", "detail" => "", "blocks" => true } ], finished_at: Time.current)

      expect(decisions.end_discount(variant)).to be(true)
      expect(discount).to have_attributes(closed?: true, ended_at: ended_at, closed_run_id: nil)
    end

    it "closes one whose write got no answer there, and one whose variant the shop no longer has" do
      decisions.set_discount(variant, amount: 50)
      discount.update!(sent: { "change" => "start", "regular" => "500.0", "price" => "450.0", "compare_at" => "500.0", "from_price" => "500.0", "from_compare_at" => nil, "run_id" => SecureRandom.uuid }, sent_at: 1.hour.ago)
      decisions.end_discount(variant)
      expect(discount.closed?).to be(false)
      push = prepared.shop_pushes.create!(dry_run: true, status: "planned", action: "maintain", started_by: by, shopify_product_id: prepared.shop_product.shopify_product_id, product_status: "ACTIVE",
                                          problems: [ { "code" => "discount_variant_missing", "detail" => "another-sku: the shop no longer has it", "blocks" => false } ], finished_at: Time.current)
      expect(decisions.end_discount(variant)).to be(false)

      push.dup.tap { |later| later.problems = [ { "code" => "discount_variant_missing", "detail" => "#{variant.sku}: the shop no longer has it", "blocks" => false } ] }.save!
      expect(decisions.end_discount(variant)).to be(true)
      expect(discount).to have_attributes(closed?: true, unanswered?: false)
    end

    it "logs nothing where there is nothing to end" do
      expect(decisions.end_discount(variant)).to be(false)
      expect(prepared.decisions).to be_empty
    end

    it "lets a person enter a new discount once the old one is closed" do
      decisions.set_discount(variant, amount: 50)
      decisions.end_discount(variant)

      decisions.set_discount(variant, amount: 30)

      expect(variant.discounts.map { |row| [ row.amount_eur, row.closed? ] }).to eq([ [ BigDecimal("50"), true ], [ BigDecimal("30"), false ] ])
    end
  end

  it "keeps the link of a product the shop had once a discount was entered" do
    had = stocked_product(skus: [ "other-statue" ])
    decisions(had).set_discount(had.shop_variants.sole, amount: 20)
    decisions(had).end_discount(had.shop_variants.sole)

    expect { decisions(had).unlink_shop_product }.to raise_error(Imports::Error, "A discount was entered for this product, so the link stays.")
    expect(had.reload.shop_product).to be_present
  end

  it "changes nothing while another process is preparing the product" do
    other = open_session
    other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{prepared.id})")

    expect { decisions.set_discount(variant, amount: 50) }.to raise_error(Imports::Busy)
    expect { decisions.end_discount(variant) }.to raise_error(Imports::Busy)
    expect(Discount.count).to eq(0)
    expect(prepared.decisions).to be_empty
  ensure
    other&.close
  end
end
