require "rails_helper"

RSpec.describe Shopify::PushReport do
  let(:prepared) { instance_double(PreparedProduct, id: 5, supplier_product: nil) }

  def push(**attributes)
    ShopPush.new(action: "complete", dry_run: true, status: "planned", shopify_product_id: "gid://shopify/Product/7001", steps: [], problems: [], **attributes)
  end

  it "says that a product lacks nothing when a dry run found no step to take" do
    expect(described_class.text(push, prepared)).to eq("Prepared product 5: DRY RUN, nothing was sent: the shop's product lacks nothing (complete gid://shopify/Product/7001)")
  end

  it "lists the steps of a dry run that found something to add" do
    steps = [ { "name" => "metafields", "status" => "planned", "operation" => "SetMetafields", "variables" => { "metafields" => [ { "key" => "edition" } ] } } ]

    expect(described_class.text(push(steps: steps), prepared)).to eq(<<~TEXT.chomp)
      Prepared product 5: DRY RUN, nothing was sent (complete gid://shopify/Product/7001)
        planned  metafields      SetMetafields: edition
    TEXT
  end
end
