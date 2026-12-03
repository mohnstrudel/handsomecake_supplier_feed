require "rails_helper"

# The lookups the REST API and the MCP endpoint share.
RSpec.describe Api::ProductQuery do
  let(:supplier) { create(:fnc_supplier) }

  describe "#scope" do
    it "returns everything without filters" do
      products = [ create(:product, supplier: supplier), create(:product, :published, supplier: supplier) ]

      expect(described_class.new.scope).to match_array(products)
    end

    it "filters by supplier, status, availability, studio, franchise and search term" do
      match = create(:product, :published, supplier: supplier, studio: "Singularity Studio", franchise: "Elden Ring", original_title: "Messmer", availability: "preorder")
      create(:product, :published, supplier: supplier, studio: "Other Studio", franchise: "Elden Ring", original_title: "Messmer")
      create(:product, :published, supplier: create(:supplier), studio: "Singularity Studio", franchise: "Elden Ring", original_title: "Messmer")

      query = described_class.new(supplier: supplier, statuses: %w[complete], availabilities: %w[preorder], studio: " singularity studio ", franchise: "ELDEN RING", search: "messm")

      expect(query.scope).to eq([ match ])
    end

    it "reads `since` against the column the listing is ordered by, and `updated_since` against content changes" do
      old = create(:product, :published, supplier: supplier, published_at: 5.days.ago, content_changed_at: 1.hour.ago)
      recent = create(:product, :published, supplier: supplier, published_at: 1.day.ago, content_changed_at: 1.day.ago)

      expect(described_class.new(since: 2.days.ago).scope).to eq([ recent ])
      expect(described_class.new(updated_since: 2.hours.ago).scope).to eq([ old ])
    end
  end

  describe "#listing_order_column" do
    it "is the publication time, or the discovery time when unpublished products are asked for" do
      expect(described_class.new.listing_order_column).to eq("published_at")
      expect(described_class.new(statuses: %w[complete partial]).listing_order_column).to eq("published_at")
      expect(described_class.new(statuses: %w[complete pending]).listing_order_column).to eq("first_seen_at")
      expect(described_class.new(statuses: %w[failed]).listing_order_column).to eq("first_seen_at")
    end
  end

  describe ".find" do
    let!(:product) { create(:product, :published, supplier: supplier, external_id: "21577") }

    it "finds a product by its feed id, given as number or text" do
      expect(described_class.find(product.id)).to eq(product)
      expect(described_class.find(product.id.to_s)).to eq(product)
    end

    it "finds a product by supplier and the supplier's id" do
      expect(described_class.find("fnc:21577")).to eq(product)
      expect(described_class.find("FNC:21577")).to eq(product)
    end

    it "raises RecordNotFound for anything else" do
      [ 0, -1, "abc", "21577", "other:21577", "fnc:1", "", nil, "1 OR 1=1" ].each do |reference|
        next if reference.to_s == product.id.to_s

        expect { described_class.find(reference) }.to raise_error(ActiveRecord::RecordNotFound), "#{reference.inspect} was found"
      end
    end

    it "loads variants and images with the product" do
      create(:product_variant, product: product)
      create(:product_image, product: product)

      found = described_class.find(product.id)

      expect(found.association(:variants)).to be_loaded
      expect(found.association(:images)).to be_loaded
      expect(found.association(:supplier)).to be_loaded
    end
  end

  describe ".changes_since" do
    it "groups the newest changes by product" do
      product = create(:product, :published, supplier: supplier)
      other = create(:product, :published, supplier: supplier)
      create(:product_change, product: product, detected_at: 3.days.ago)
      newer = create(:product_change, product: product, detected_at: 1.hour.ago)
      newest = create(:product_change, product: product, detected_at: 1.minute.ago)

      changes = described_class.changes_since([ product, other ], 1.day.ago)

      expect(changes).to eq(product.id => [ newest, newer ])
      expect(described_class.changes_since([ product ], 1.day.ago, per_product: 1)).to eq(product.id => [ newest ])
    end
  end
end
