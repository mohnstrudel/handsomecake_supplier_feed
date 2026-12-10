require "rails_helper"

# The row that says which product of the shop a prepared product is.
RSpec.describe ShopProduct do
  let(:prepared) { create(:prepared_product) }

  def link(**changes) = described_class.new({ prepared_product: prepared, shopify_product_id: "gid://shopify/Product/7001", origin: "existing", linked_by: "owner@example.com" }.merge(changes))

  it "is a product of the shop, with an origin and a name" do
    expect(link).to be_valid
    expect(link(shopify_product_id: "7001")).not_to be_valid
    expect(link(shopify_product_id: "gid://shopify/ProductVariant/7001")).not_to be_valid
    expect(link(origin: "guessed")).not_to be_valid
    expect(link(basis: "hunch")).not_to be_valid
    expect(link(linked_by: " ")).not_to be_valid
  end

  it "writes a product's number as the shop's ID" do
    expect(described_class.gid(" 7001 ")).to eq("gid://shopify/Product/7001")
    expect(described_class.gid("gid://shopify/Product/7001")).to eq("gid://shopify/Product/7001")
    expect(link.number).to eq("7001")
  end

  it "is one per prepared product and one per product of the shop, also for the database" do
    link.save!
    other = create(:prepared_product)

    expect(link(prepared_product: other)).not_to be_valid
    expect(link(shopify_product_id: "gid://shopify/Product/7002")).not_to be_valid
    expect { link(prepared_product: other).save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "is refused by the database with an unknown origin or an ID that is no product" do
    expect { link(origin: "guessed").save!(validate: false) }.to raise_error(ActiveRecord::StatementInvalid, /shop_products_origin_known/)
  end

  it "is refused by the database with an ID that is no product" do
    expect { link(shopify_product_id: "gid://shopify/Collection/1").save!(validate: false) }.to raise_error(ActiveRecord::StatementInvalid, /shop_products_id_is_a_product/)
  end

  it "keeps its prepared product from being deleted: the link is what prevents a second product in the shop" do
    link.save!

    expect { prepared.reload.destroy }.to raise_error(ActiveRecord::DeleteRestrictionError)
    expect(PreparedProduct.exists?(prepared.id)).to be(true)
  end

  it "keeps it for the database as well" do
    link.save!

    expect { PreparedProduct.where(id: prepared.id).delete_all }.to raise_error(ActiveRecord::InvalidForeignKey)
  end
end
