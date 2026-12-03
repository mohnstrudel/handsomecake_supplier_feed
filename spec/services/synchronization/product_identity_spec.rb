require "rails_helper"

# Duplicate prevention: one row per supplier product, whichever way it is first seen.
RSpec.describe Synchronization::ProductIdentity do
  let!(:supplier) { create(:fnc_supplier) }
  let(:identity) { described_class.new(supplier) }
  let(:url) { fnc_url("messmer") }

  def find_or_create(external_id:, url:)
    identity.find_or_create(external_id: external_id, url: url, attributes: { first_seen_at: Time.current, last_seen_at: Time.current })
  end

  describe "#find_or_create" do
    it "creates a product once and finds it afterwards" do
      product, created = find_or_create(external_id: "21577", url: url)
      again, created_again = find_or_create(external_id: "21577", url: url)

      expect([ created, created_again ]).to eq([ true, false ])
      expect(again).to eq(product)
      expect(supplier.products.count).to eq(1)
    end

    it "lets a product first known only by URL adopt its supplier ID later" do
      stub, = find_or_create(external_id: nil, url: url)
      expect(stub.external_id).to be_nil

      product, created = find_or_create(external_id: "21577", url: url)

      expect(created).to be(false)
      expect(product).to eq(stub)
      expect(product.reload.external_id).to eq("21577")
      expect(supplier.products.count).to eq(1)
    end

    it "keeps the row when the supplier changes the product's URL" do
      product, = find_or_create(external_id: "21577", url: url)
      moved, created = find_or_create(external_id: "21577", url: "#{FncHelpers::FNC_BASE}/pre-order-messmer-renamed/")

      expect(created).to be(false)
      expect(moved).to eq(product)
      expect(product.reload.source_url).to eq("#{FncHelpers::FNC_BASE}/pre-order-messmer-renamed/")
      expect(product.raw_data["previous_source_urls"]).to eq([ url ])
    end

    it "merges a URL-only stub into the product that already has the ID" do
      product, = find_or_create(external_id: "21577", url: "#{FncHelpers::FNC_BASE}/old-slug/")
      stub, = find_or_create(external_id: nil, url: url)
      stub.update_columns(first_seen_at: 10.days.ago)

      merged, created = find_or_create(external_id: "21577", url: url)

      expect(created).to be(false)
      expect(merged).to eq(product)
      expect(Product.exists?(stub.id)).to be(false)
      expect(product.reload.source_url).to eq(url)
      expect(product.first_seen_at).to be_within(1.second).of(10.days.ago)
      expect(supplier.products.count).to eq(1)
    end

    it "flags a URL that the supplier reassigned to a different product instead of failing" do
      old, = find_or_create(external_id: "100", url: url)
      new_product, = find_or_create(external_id: "200", url: "#{FncHelpers::FNC_BASE}/other/")

      result, = find_or_create(external_id: "200", url: url)

      expect(result).to eq(new_product)
      expect(new_product.reload.source_url).to eq(url)
      expect(old.reload.source_url).to start_with("#{url}#superseded-")
      expect(old).to have_attributes(needs_review: true, external_id: "100")
      expect(old.warnings.map { |warning| warning["code"] }).to include("source_url_reassigned")
      expect(supplier.products.count).to eq(2)
    end

    it "treats a blank ID as no ID" do
      first, = find_or_create(external_id: "", url: url)
      second, = find_or_create(external_id: "  ", url: "#{FncHelpers::FNC_BASE}/another/")

      expect([ first.external_id, second.external_id ]).to eq([ nil, nil ])
      expect(supplier.products.count).to eq(2)
    end

    it "keeps the same ID apart for different suppliers" do
      other = create(:supplier)
      find_or_create(external_id: "21577", url: url)
      _, created = described_class.new(other).find_or_create(external_id: "21577", url: "#{other.base_url}/x/", attributes: {})

      expect(created).to be(true)
      expect(Product.where(external_id: "21577").count).to eq(2)
    end

    it "recovers when another process creates the same product at the same moment" do
      existing = create(:product, supplier: supplier, external_id: "21577", source_url: url)
      calls = 0
      allow(identity).to receive(:locate).and_wrap_original do |original, **arguments|
        calls += 1
        calls == 1 ? [ nil, nil ] : original.call(**arguments)
      end

      product, created = find_or_create(external_id: "21577", url: url)

      expect(created).to be(false)
      expect(product).to eq(existing)
      expect(supplier.products.count).to eq(1)
    end
  end

  describe "database constraints" do
    it "reject a second row with the same supplier and external ID" do
      create(:product, supplier: supplier, external_id: "21577")
      duplicate = build(:product, supplier: supplier, external_id: "21577")

      expect(duplicate).not_to be_valid
      expect { duplicate.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "reject a second row with the same supplier and canonical URL" do
      create(:product, supplier: supplier, external_id: "1", source_url: url)
      duplicate = build(:product, supplier: supplier, external_id: "2", source_url: url)

      expect { duplicate.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "allow several products without an external ID" do
      create(:product, supplier: supplier, external_id: nil)

      expect { create(:product, supplier: supplier, external_id: nil) }.not_to raise_error
    end

    it "allow only one primary image per product" do
      product = create(:product, supplier: supplier)
      create(:product_image, product: product, primary: true)

      expect { create(:product_image, product: product, primary: true) }.to raise_error(ActiveRecord::RecordNotUnique)
    end
  end

  describe "identity found on the product page (ProductSync)" do
    before do
      stub_fnc_robots
      stub_fnc_product("messmer")
    end

    let(:sync) { Synchronization::ProductSync.new(supplier: supplier) }

    it "gives a manually imported URL its supplier ID" do
      stub = Synchronization::ManualImport.new(url).call.product
      result = sync.call(stub)

      expect(result.outcome).to eq(:created)
      expect(result.product).to eq(stub)
      expect(stub.reload).to have_attributes(external_id: "21577", source_url: url, extraction_status: "complete")
    end

    it "does not duplicate a product that is imported manually and then found in the catalog" do
      stub = Synchronization::ManualImport.new(url).call.product
      sync.call(stub)
      stub_fnc_catalog_pages([ %w[messmer] ])
      run = Synchronization::Runner.new(supplier, trigger: "spec").call

      expect(run).to have_attributes(status: "succeeded", products_discovered: 0, products_created: 0)
      expect(supplier.products.count).to eq(1)
      expect(a_request(:get, url)).to have_been_made.once
    end

    it "folds an old-URL stub into the product that already carries the ID" do
      existing = create(:product, supplier: supplier, external_id: "21577", source_url: url, first_seen_at: 1.day.ago)
      old_url = "#{FncHelpers::FNC_BASE}/messmer-old-slug/"
      stub = create(:product, supplier: supplier, external_id: nil, source_url: old_url, first_seen_at: 9.days.ago)
      stub_request(:get, old_url).to_return(status: 200, body: fnc_fixture("messmer.html"), headers: { "Content-Type" => "text/html" })

      result = sync.call(stub)

      expect(result.product).to eq(existing)
      expect(Product.exists?(stub.id)).to be(false)
      expect(existing.reload).to have_attributes(extraction_status: "complete", source_url: url)
      expect(existing.first_seen_at).to be_within(1.second).of(9.days.ago)
      expect(supplier.products.count).to eq(1)
    end

    it "refuses to overwrite a product when its URL starts serving a different product" do
      product = create(:product, :published, supplier: supplier, external_id: "11111", source_url: url, studio: "Kept Studio")
      result = sync.call(product)

      expect(result).to be_failed
      expect(result.error).to be_a(Synchronization::IdentityConflictError)
      expect(product.reload).to have_attributes(external_id: "11111", studio: "Kept Studio", extraction_status: "complete")
      expect(product.last_error["class"]).to eq("Synchronization::IdentityConflictError")
    end

    it "records a changed canonical URL in the product's history" do
      old_url = "#{FncHelpers::FNC_BASE}/messmer-old-slug/"
      product = create(:product, :published, supplier: supplier, external_id: "21577", source_url: old_url)
      stub_request(:get, old_url).to_return(status: 200, body: fnc_fixture("messmer.html"), headers: { "Content-Type" => "text/html" })
      sync.call(product)

      expect(product.reload.source_url).to eq(url)
      change = product.changes_log.find_by!(change_type: "source_url_change")
      expect(change).to have_attributes(previous_value: old_url, new_value: url)
    end
  end
end
