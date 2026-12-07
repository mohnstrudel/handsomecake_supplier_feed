require "rails_helper"

RSpec.describe Imports::Intake do
  let(:supplier) { create(:fnc_supplier) }
  let(:product) { create(:product, :published, supplier: supplier, external_id: "21577") }

  it "gives a listing its prepared product, with the supplier's ID as its identity" do
    prepared = described_class.call(product)

    expect(prepared).to have_attributes(import_key: "fnc:21577", state: "new", eligibility: "undecided")
    expect(prepared.supplier_product).to eq(product)
    expect(prepared.primary_source).to have_attributes(role: "primary", source_url: product.source_url)
  end

  it "does so once, however often it is asked" do
    first = described_class.call(product)

    expect(described_class.call(product)).to eq(first)
    expect(described_class.call(Product.find(product.id))).to eq(first)
    expect(PreparedProduct.count).to eq(1)
    expect(PreparedProductSource.count).to eq(1)
  end

  it "identifies a listing without an ID by its address" do
    product.update!(external_id: nil)

    expect(described_class.call(product).import_key).to match(/\Afnc:url:[0-9a-f]{20}\z/)
  end

  it "does not take in a listing that has not been extracted" do
    pending_product = create(:product, supplier: supplier)

    expect { described_class.call(pending_product) }.to raise_error(Imports::Error, /has not been extracted yet/)
    expect(PreparedProduct.count).to eq(0)
  end

  it "cannot create a second prepared product for the same identity" do
    described_class.call(product)

    expect { PreparedProduct.create!(import_key: "fnc:21577") }.to raise_error(ActiveRecord::RecordInvalid)
    expect { PreparedProduct.new(import_key: "fnc:21577").save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "gives the prepared product its listing back when the supplier's row was replaced" do
    prepared = described_class.call(product)
    product.destroy!
    replacement = create(:product, :published, supplier: supplier, external_id: "21577")

    expect(prepared.reload.primary_source).to be_nil
    expect(described_class.call(replacement)).to eq(prepared)
    expect(prepared.reload.supplier_product).to eq(replacement)
  end

  describe "what the database guarantees" do
    let!(:prepared) { described_class.call(product) }

    it "allows one primary listing per prepared product" do
      other = create(:product, :published, supplier: supplier)

      expect { prepared.sources.create!(product: other, role: "alias", source_url: other.source_url) }.to change(PreparedProductSource, :count).by(1)
      expect { PreparedProductSource.new(prepared_product: prepared, product: create(:product, :published, supplier: supplier), role: "primary", source_url: "https://x.example/").save!(validate: false) }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "keeps the prepared product when the supplier's row goes away, and never stands in the way of the supplier data" do
      variant = create(:product_variant, product: product)
      image = create(:product_image, product: product)
      prepared_variant = create(:prepared_variant, prepared_product: prepared)
      prepared_variant.sources.create!(product_variant: variant, role: "base")
      prepared.images.create!(product_image: image, status: "approved")

      expect { variant.destroy! }.to change(PreparedVariantSource, :count).by(-1)
      expect { image.destroy! }.to change(PreparedImage, :count).by(-1)
      expect { product.destroy! }.to change(PreparedProductSource, :count).by(-1)
      expect(PreparedProduct.find(prepared.id)).to be_present
      expect(PreparedVariant.find(prepared_variant.id)).to be_present
    end

    it "keeps SKUs unique, whatever their case" do
      create(:prepared_variant, prepared_product: prepared, sku: "qy-studio-mikasa-regular-1-to-6")
      other = create(:prepared_variant, prepared_product: create(:prepared_product))

      expect { other.update!(sku: "QY-Studio-Mikasa-Regular-1-to-6") }.to raise_error(ActiveRecord::RecordInvalid)
      expect { other.update_columns(sku: "QY-Studio-Mikasa-Regular-1-to-6") }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "accepts only the four surcharges" do
      variant = create(:prepared_variant, prepared_product: prepared)

      expect { variant.update_columns(price_surcharge_eur: 15) }.not_to raise_error
      expect { variant.update_columns(price_surcharge_eur: 10) }.to raise_error(ActiveRecord::StatementInvalid, /surcharge/)
    end
  end
end
