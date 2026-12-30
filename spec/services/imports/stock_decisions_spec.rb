require "rails_helper"

# What a person decides about the stock of a prepared product: purchases,
# taking the stock of a product the shop had over, and that a closed
# listing is sold out. Each is a decision like any other: logged, under the
# product's lock.
RSpec.describe Imports::Decisions do
  include ShopifyHelpers

  let(:by) { "owner@example.com" }

  def decisions(prepared) = described_class.new(prepared, by: by)
  def logged(prepared) = prepared.decisions.order(:id).map(&:action)

  describe "a purchase" do
    let(:prepared) { stocked_product(origin: "created", managed: true) }
    let(:variant) { prepared.shop_variants.sole }

    it "is recorded, logged and counted from the day the import manages the variant" do
      expect(decisions(prepared).record_purchase(variant, quantity: "3", purchased_on: Date.current.iso8601, reference: "PO-1")).to be(true)

      expect(variant.purchases.sole).to have_attributes(quantity: 3, purchased_on: Date.current, reference: "PO-1", source: "manual", entered_by: by)
      expect(variant.purchased).to eq(3)
      expect(prepared.decisions.sole).to have_attributes(action: "record_purchase", decided_by: by)
      expect(prepared.decisions.sole.details).to include("quantity" => 3, "counted" => true)
    end

    # The shop never had a unit of a variant the import created that the
    # import does not know of: nothing can be counted twice.
    it "counts whatever its date for a variant the import created" do
      decisions(prepared).record_purchase(variant, quantity: 2, purchased_on: 1.month.ago.to_date)

      expect(variant.purchased).to eq(2)
      expect(prepared.decisions.sole.details).to include("counted" => true)
    end

    it "is kept and not counted when it is dated before the stock of the variant was taken over" do
      taken_over = stocked_product(origin: "existing", managed: true)
      had = taken_over.shop_variants.sole

      decisions(taken_over).record_purchase(had, quantity: 2, purchased_on: 1.month.ago.to_date)
      decisions(taken_over).record_purchase(had, quantity: 1, purchased_on: Date.current)

      expect(had.purchases.count).to eq(2)
      expect(had.purchased).to eq(1)
      expect(taken_over.decisions.order(:id).map { |decision| decision.details["counted"] }).to eq([ false, true ])
    end

    it "is recorded once: the same again changes nothing, other numbers under the reference are refused" do
      decisions(prepared).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-1")

      expect(decisions(prepared).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-1")).to be(false)
      expect { decisions(prepared).record_purchase(variant, quantity: 4, purchased_on: Date.current, reference: "PO-1") }.to raise_error(Imports::Error, /Void that purchase first/)
      expect(variant.purchases.count).to eq(1)
    end

    it "is a whole number of units above 0, dated, and not in the future" do
      [ [ 0, Date.current ], [ "1.5", Date.current ], [ -1, Date.current ], [ 1, "yesterday" ], [ 1, FeedSettings.business_day + 1 ] ].each do |quantity, date|
        expect { decisions(prepared).record_purchase(variant, quantity: quantity, purchased_on: date) }.to raise_error(Imports::Error)
      end
      expect(Purchase.count).to eq(0)
    end

    # A purchase is dated as the owner counts days: in the shop's time zone,
    # whose day begins an hour (winter) or two (summer) before the UTC day.
    it "may be dated today in the shop's time zone, also in the first hour of its day, and not tomorrow" do
      {
        Time.utc(2026, 12, 10, 23, 30) => Date.new(2026, 12, 11), # 00:30 in Berlin
        Time.utc(2027, 7, 10, 22, 30) => Date.new(2027, 7, 11),   # 00:30 in Berlin, summer time
        Time.utc(2026, 12, 10, 22, 30) => Date.new(2026, 12, 10)  # 23:30 in Berlin
      }.each do |now, today|
        travel_to(now) do
          expect(decisions(prepared).record_purchase(variant, quantity: 1, purchased_on: today.iso8601, reference: "PO-#{today}")).to be(true)
          expect { decisions(prepared).record_purchase(variant, quantity: 1, purchased_on: (today + 1).iso8601) }.to raise_error(Imports::Error, "The date of a purchase cannot be in the future.")
        end
      end
      expect(variant.purchases.order(:id).pluck(:purchased_on)).to eq([ Date.new(2026, 12, 11), Date.new(2027, 7, 11), Date.new(2026, 12, 10) ])
    end

    it "is of a variant of this product" do
      other = stocked_product(skus: [ "other-statue" ])
      expect { decisions(prepared).record_purchase(other.shop_variants.sole, quantity: 1, purchased_on: Date.current) }.to raise_error(ArgumentError)
    end

    it "is voided, never deleted, and no longer counts" do
      decisions(prepared).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-1")
      purchase = variant.purchases.sole

      decisions(prepared).void_purchase(purchase)

      expect(purchase.reload).to have_attributes(voided_by: by, voided_at: be_present)
      expect(variant.purchased).to eq(0)
      expect(logged(prepared)).to eq(%w[record_purchase void_purchase])
      expect { purchase.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { purchase.update!(quantity: 5) }.to raise_error(ActiveRecord::ActiveRecordError)
      # The reference is free again once the purchase that had it is voided.
      expect(decisions(prepared).record_purchase(variant, quantity: 4, purchased_on: Date.current, reference: "PO-1")).to be(true)
    end

    it "keeps the link of a product the shop had" do
      had = stocked_product(skus: [ "other-statue" ])
      decisions(had).record_purchase(had.shop_variants.sole, quantity: 1, purchased_on: Date.current)

      expect { decisions(had).unlink_shop_product }.to raise_error(Imports::Error, /the link stays/)
    end
  end

  describe "taking the stock of a product the shop had over" do
    let(:now) { Time.current }
    let(:prepared) { stocked_product(skus: %w[messmer-regular messmer-deluxe]) }
    let(:variants) { prepared.shop_variants.order(:id).to_a }

    before { read_shop_references }

    def seen = variants.to_h { |variant| [ variant.id.to_s, variant.reload.shop_read_at&.utc&.iso8601(6) ] }

    it "makes the stock the import's: what the shop had counts as offered, the stated units as bought" do
      shop_stated(variants.first, 5)
      shop_stated(variants.last, 0)

      decisions(prepared).take_over_stock({ variants.first.id.to_s => "3", variants.last.id.to_s => "0" }, seen: seen)

      first, last = variants.map(&:reload)
      expect(first).to have_attributes(managed_by: by, location_id: StockHelpers::STOCK_LOCATION, purchases_count_from: FeedSettings.business_day + 1)
      expect([ first.offered, first.purchased, last.offered, last.purchased ]).to eq([ 5, 3, 0, 0 ])
      expect(first.stock_entries.sole).to have_attributes(reason: "take_over", quantity_before: nil, quantity_after: 5)
      expect(first.purchases.sole).to have_attributes(source: "take_over", quantity: 3)
      expect(last.purchases).to be_empty
      expect(prepared.decisions.sole.details["variants"]).to eq(
        [ { "shop_variant" => first.shopify_variant_id, "shop_had" => 5, "own_units" => 3 }, { "shop_variant" => last.shopify_variant_id, "shop_had" => 0, "own_units" => 0 } ]
      )
    end

    # #107: the export proposes, the person states. What is taken and written is as without it.
    it "logs beside the stated units what StoreMate's export in use proposed, for the variants it names" do
      decide_warehouses
      variants.each { |variant| shop_stated(variant, 5) }
      upload = Stock::Storemate::Intake.new(by: by).call(purchases: storemate_file(storemate_csv([ storemate_row_for(variants.first, 1, units: storemate_units(free: 4, linked: 1)) ])),
                                                         sales: storemate_file(unlinked_sales_csv([ [ 40, 60, 1 ] ])))
      upload.use!(by: by)
      # A newer one that only waits says something else, and is not asked.
      Stock::Storemate::Intake.new(by: by).call(purchases: storemate_file(storemate_csv([ storemate_row_for(variants.last, 1, units: storemate_units(free: 9)) ])))

      decisions(prepared).take_over_stock({ variants.first.id => 2, variants.last.id => 0 }, seen: seen)

      expect(prepared.decisions.sole.details["variants"]).to eq(
        [ { "shop_variant" => variants.first.shopify_variant_id, "shop_had" => 5, "own_units" => 2, "export" => { "upload" => upload.id, "source" => "upload", "free" => 4, "unlinked_sales" => 1, "proposed" => 3 } },
          { "shop_variant" => variants.last.shopify_variant_id, "shop_had" => 5, "own_units" => 0 } ]
      )
      expect(variants.first.reload.purchases.sole).to have_attributes(source: "take_over", quantity: 2)
      expect(variants.last.reload.purchases).to be_empty
    end

    it "does not count again a purchase dated on the day of the take-over: the stated units hold it" do
      shop_stated(variants.first, 2)
      shop_stated(variants.last, 2)
      decisions(prepared).take_over_stock({ variants.first.id => 1, variants.last.id => 0 }, seen: seen)
      decisions(prepared).record_purchase(variants.first.reload, quantity: 2, purchased_on: FeedSettings.business_day)

      expect(variants.first.reload.purchased).to eq(1)
    end

    # The day of the take-over is the owner's day, in the shop's time zone:
    # at 00:30 there it is the day the UTC clock has not reached yet.
    it "takes the day of the take-over in the shop's time zone, also in the first hour of its day" do
      { Time.utc(2026, 12, 10, 23, 30) => Date.new(2026, 12, 11), Time.utc(2026, 12, 10, 22, 30) => Date.new(2026, 12, 10) }.each do |now, day|
        travel_to(now) do
          taken = stocked_product(skus: [ "messmer-#{day}" ])
          variant = taken.shop_variants.sole
          shop_stated(variant, 2)
          decisions(taken).take_over_stock({ variant.id => 1 }, seen: { variant.id => variant.shop_read_at.utc.iso8601(6) })
          decisions(taken).record_purchase(variant.reload, quantity: 2, purchased_on: day)

          expect(variant.purchases_count_from).to eq(day + 1)
          expect(variant.purchases.map { |purchase| [ purchase.source, purchase.purchased_on ] }).to eq([ [ "take_over", day ], [ "manual", day ] ])
          expect(variant.purchased).to eq(1)
          expect([ variant.counts_from?(day), variant.counts_from?(day + 1) ]).to eq([ false, true ])
        end
      end
    end

    it "rests on the reading the person saw, of every variant, not older than 30 minutes" do
      shop_stated(variants.first, 2)
      expect { decisions(prepared).take_over_stock({ variants.first.id => 1, variants.last.id => 0 }, seen: seen) }.to raise_error(Imports::Error, /is not known yet/)

      shop_stated(variants.last, 1, at: 31.minutes.ago)
      expect { decisions(prepared).take_over_stock({ variants.first.id => 1, variants.last.id => 0 }, seen: seen) }.to raise_error(Imports::Error, /more than 30 minutes ago/)

      shop_stated(variants.last, 1)
      looked = seen
      shop_stated(variants.first, 1, at: 1.second.from_now)
      expect { decisions(prepared).take_over_stock({ variants.first.id => 1, variants.last.id => 0 }, seen: looked) }.to raise_error(Imports::Error, /after you opened the page/)
      expect { decisions(prepared).take_over_stock({ variants.first.id => 1 }, seen: seen) }.to raise_error(Imports::Error, /how many units/)
      expect { decisions(prepared).take_over_stock({ variants.first.id => "-1", variants.last.id => 0 }, seen: seen) }.to raise_error(Imports::Error, /whole number/)

      expect(ShopVariant.managed.count).to eq(0)
      expect(StockEntry.count + Purchase.count).to eq(0)
    end

    it "is for a product the shop had: one the import created is the import's from the start" do
      created = stocked_product(origin: "created", managed: true)
      expect { decisions(created).take_over_stock({}, seen: {}) }.to raise_error(Imports::Error, /keeps the stock already/)
    end

    it "keeps the link from then on" do
      shop_stated(variants.first, 2)
      shop_stated(variants.last, 2)
      decisions(prepared).take_over_stock({ variants.first.id => 0, variants.last.id => 0 }, seen: seen)

      expect { decisions(prepared).unlink_shop_product }.to raise_error(Imports::Error, /the link stays/)
    end
  end

  # The owner's rule changed (2026-12-11, confirmed 2026-12-13): a closed
  # or gone listing gives the owner's own units, otherwise 0, and nobody has
  # to say it is sold out. The examples of the person's word went with it.
  describe "a closed listing" do
    it "needs no word: the stock rule takes the offer to 0, and there is no decision for it" do
      prepared = stocked_product(origin: "created", managed: true, listing: { availability: "discontinued" })
      variant = prepared.shop_variants.sole
      started_with(variant)
      shop_stated(variant, 2)

      expect(variant.decision(Stock::Supply.new.of(variant.prepared_variant))).to have_attributes(target: 0, reason: "listing_closed")
      expect(decisions(prepared)).not_to respond_to(:declare_listing_sold_out)
      expect(decisions(prepared)).not_to respond_to(:withdraw_listing_sold_out)
    end
  end
end
