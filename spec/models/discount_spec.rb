require "rails_helper"

# A fixed amount off the price of a variant of the shop (owner,
# 2026-12-10; docs/SHOPIFY.md, "Discounts"): what a row says from the
# database and the business day alone.
RSpec.describe Discount do
  let!(:variant) { stocked_product(origin: "created").shop_variants.sole }
  let(:day) { Date.new(2026, 12, 20) }

  def discount(**changes) = variant.discounts.create!({ amount_eur: BigDecimal("50"), entered_by: "owner@example.com" }.merge(changes))
  def written(**changes) = { regular_price_eur: BigDecimal("1520"), sale_price_eur: BigDecimal("1470"), written_at: Time.current, written_run_id: SecureRandom.uuid }.merge(changes)
  # Past the validations, in a savepoint: a row the database refuses must not end the example's transaction.
  def raw(**changes)
    described_class.transaction(requires_new: true) do
      described_class.insert_all!([ { shop_variant_id: variant.id, amount_eur: BigDecimal("50"), entered_by: "owner@example.com" }.merge(changes) ])
    end
  end

  describe "its constraints" do
    it "takes an amount above 0" do
      expect { discount(amount_eur: 0) }.to raise_error(ActiveRecord::RecordInvalid)
      expect { raw(amount_eur: 0) }.to raise_error(ActiveRecord::StatementInvalid, /discounts_amount_positive/)
      expect { raw(amount_eur: BigDecimal("-5")) }.to raise_error(ActiveRecord::StatementInvalid, /discounts_amount_positive/)
    end

    it "says who took it back, with when" do
      expect { raw(ended_at: Time.current) }.to raise_error(ActiveRecord::StatementInvalid, /discounts_ended_says_who/)
      expect { raw(ended_by: "owner@example.com") }.to raise_error(ActiveRecord::StatementInvalid, /discounts_ended_says_who/)
    end

    it "records what a run wrote whole or not at all" do
      %i[regular_price_eur sale_price_eur written_at written_run_id].each do |left_out|
        expect { raw(**written.except(left_out)) }.to raise_error(ActiveRecord::StatementInvalid, /discounts_written_together/), "without #{left_out}"
      end
      expect { raw(**written) }.not_to raise_error
    end

    it "records a sale price above 0 and below the regular price" do
      expect { raw(**written(sale_price_eur: BigDecimal("1520"))) }.to raise_error(ActiveRecord::StatementInvalid, /discounts_sale_below_regular/)
      expect { raw(**written(sale_price_eur: BigDecimal("1600"))) }.to raise_error(ActiveRecord::StatementInvalid, /discounts_sale_below_regular/)
      expect { raw(**written(sale_price_eur: BigDecimal("0"))) }.to raise_error(ActiveRecord::StatementInvalid, /discounts_sale_below_regular/)
    end

    it "names a closing run only for a closed discount" do
      expect { raw(closed_run_id: SecureRandom.uuid) }.to raise_error(ActiveRecord::StatementInvalid, /discounts_closed_by_a_run_is_closed/)
      expect { raw(closed_at: Time.current) }.not_to raise_error
    end

    it "keeps one open discount per variant, and any number of closed ones" do
      first = discount
      expect { discount }.to raise_error(ActiveRecord::RecordInvalid, /open discount already/)
      expect { raw }.to raise_error(ActiveRecord::RecordNotUnique, /index_discounts_one_open_per_variant/)

      first.update!(closed_at: Time.current)
      expect(discount).to be_persisted
      expect { raw(closed_at: Time.current) }.not_to raise_error
    end

    it "keeps money as a decimal" do
      expect(discount(amount_eur: "49.90").amount_eur).to eq(BigDecimal("49.90"))
      expect(described_class.columns_hash.values_at("amount_eur", "regular_price_eur", "sale_price_eur").map(&:type)).to all(eq(:decimal))
    end
  end

  it "is not changed once closed, and never deleted" do
    row = discount
    expect { row.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { row.delete }.to raise_error(ActiveRecord::ReadOnlyRecord)

    row.update!(ended_at: Time.current, ended_by: "owner@example.com", closed_at: Time.current)
    expect(row.reload).to be_readonly
    expect { row.update!(amount_eur: 20) }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { row.update!(closed_at: nil) }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(row.reload).to have_attributes(amount_eur: BigDecimal("50"))
  end

  describe "#on?" do
    it "holds on its last day and is over the day after, in the owner's time zone" do
      row = discount(ends_on: Date.new(2026, 12, 31))

      expect(row.on?(FeedSettings.business_day(Time.utc(2026, 12, 31, 22, 59)))).to be(true)
      expect(row.on?(FeedSettings.business_day(Time.utc(2026, 12, 31, 23, 0)))).to be(false)
      expect(row.on?(Date.new(2027, 1, 1))).to be(false)
    end

    it "holds without a last day until a person takes it back" do
      row = discount
      expect(row.on?(Date.new(2030, 1, 1))).to be(true)

      row.update!(ended_at: Time.current, ended_by: "owner@example.com")
      expect(row.on?(Date.new(2026, 1, 1))).to be(false)
    end
  end

  describe "#state and #run_due?" do
    it "waits for a run while it is on and no run wrote it" do
      row = discount(ends_on: day)
      expect([ row.state(day), row.run_due?(day) ]).to eq([ "waiting", true ])
    end

    it "is in the shop once a run wrote it, and due again only for another amount" do
      row = discount(**written)
      expect([ row.state(day), row.run_due?(day) ]).to eq([ "in_shop", false ])

      row.update!(amount_eur: BigDecimal("70"))
      expect([ row.state(day), row.run_due?(day) ]).to eq([ "in_shop", true ])
    end

    it "is over in the shop after its last day or once taken back, until a run put the price back" do
      row = discount(ends_on: day - 1, **written)
      expect([ row.state(day), row.run_due?(day), row.over_from ]).to eq([ "over_in_shop", true, day ])
      row.update!(closed_at: Time.current, closed_run_id: SecureRandom.uuid)

      taken_back = discount(**written)
      taken_back.update!(ended_at: Time.utc(2026, 12, 18, 23, 30), ended_by: "owner@example.com")
      expect([ taken_back.state(day), taken_back.run_due?(day), taken_back.over_from ]).to eq([ "over_in_shop", true, Date.new(2026, 12, 19) ])
    end

    it "lapsed when it was over before any run wrote it" do
      row = discount(ends_on: day - 1)
      expect([ row.state(day), row.run_due?(day) ]).to eq([ "lapsed", false ])
    end

    it "is closed, and due for nothing, once it is out of the shop" do
      row = discount(**written, ended_at: Time.current, ended_by: "owner@example.com")
      row.update!(closed_at: Time.current, closed_run_id: SecureRandom.uuid)

      expect([ row.state(day), row.run_due?(day) ]).to eq([ "closed", false ])
      expect(described_class.not_closed).to be_empty
      expect(described_class.closed).to eq([ row ])
    end
  end
end
