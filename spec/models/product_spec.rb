require "rails_helper"

RSpec.describe Product do
  # #114: one rule, in SQL for the lists and counts and in Ruby for the
  # publication (Synchronization::ProductPersister).
  describe "old at first sight" do
    let(:seen) { Time.utc(2026, 12, 20, 12) }

    def listing(picture, first_seen_at: seen) = create(:product, first_seen_at: first_seen_at, first_picture_at: picture)

    it "is a first picture more than seven days before the first sight, the same in SQL and in Ruby" do
      cases = {
        listing(nil) => false,
        listing(seen + 1.hour) => false,
        listing(seen) => false,
        listing(seen - 7.days + 1.second) => false,
        listing(seen - 7.days) => false,
        listing(seen - 7.days - 0.000001) => true,
        listing(seen - 7.days - 1.second) => true,
        listing(seen - 3.years) => true,
        # Across the end of the summer time in Berlin: seven days are 168 hours.
        listing(Time.utc(2026, 10, 21, 12), first_seen_at: Time.utc(2026, 10, 28, 12)) => false,
        listing(Time.utc(2026, 10, 21, 12) - 1.second, first_seen_at: Time.utc(2026, 10, 28, 12)) => true
      }

      cases.each do |product, old|
        product.reload
        expect(product.old_at_first_sight?).to be(old), product.first_picture_at.inspect
        expect(described_class.old_at_first_sight.exists?(product.id)).to be(old), product.first_picture_at.inspect
        expect(described_class.new_at_first_sight.exists?(product.id)).to be(!old), product.first_picture_at.inspect
      end
      expect(described_class.old_at_first_sight.count + described_class.new_at_first_sight.count).to eq(cases.size)
    end
  end

  it "is new at the supplier since its first picture, without one since its first sight, and never later than that" do
    at = Time.utc(2026, 12, 20)
    pictured = create(:product, first_seen_at: at + 1.day, first_picture_at: at)
    undated = create(:product, first_seen_at: at)
    create(:product, first_seen_at: at + 1.day, first_picture_at: at - 1.second)
    create(:product, first_seen_at: at - 1.second)
    create(:product, first_seen_at: at - 30.days, first_picture_at: at + 1.day)

    expect(described_class.new_at_supplier_since(at)).to contain_exactly(pictured, undated)
  end
end
