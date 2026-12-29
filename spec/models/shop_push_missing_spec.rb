require "rails_helper"

# What a push that did not find the shop's product says (#171): from the
# database, by the latest push that looked at the product.
RSpec.describe "A product the shop no longer has" do
  def state_of(prepared) = [ ShopPush.latest_state(prepared), ShopPush.latest_states([ prepared.id ])[prepared.id] ]
  def missing?(prepared) = state_of(prepared).map { |push| push&.missing?(prepared.shop_product.shopify_product_id) == true }.uniq
  def listed?(prepared) = [ ShopProduct.missing.exists?(prepared.shop_product.id), !ShopProduct.not_missing.exists?(prepared.shop_product.id) ].uniq

  it "is missing from the push that did not find it until one reads its status again" do
    prepared = in_the_shop("ACTIVE")
    expect([ missing?(prepared), listed?(prepared) ]).to eq([ [ false ], [ false ] ])

    looked(prepared, :missing)
    expect([ missing?(prepared), listed?(prepared) ]).to eq([ [ true ], [ true ] ])
    expect(state_of(prepared).map { |push| push.status_of(prepared.shop_product.shopify_product_id) }).to eq([ nil, nil ])

    # A push that read nothing of it says nothing: the shop could not be read, or the product was busy.
    prepared.shop_pushes.create!(dry_run: true, status: "blocked", started_by: "owner@example.com", shopify_product_id: prepared.shop_product.shopify_product_id,
                                 problems: [ { "code" => "shop_not_read", "detail" => "…", "blocks" => true } ], finished_at: Time.current)
    expect([ missing?(prepared), listed?(prepared) ]).to eq([ [ true ], [ true ] ])

    looked(prepared, "DRAFT")
    expect([ missing?(prepared), listed?(prepared) ]).to eq([ [ false ], [ false ] ])
  end

  it "is not one whose creating push did not find it right afterwards, nor one another product was linked for" do
    created = in_the_shop(nil).tap { |prepared| looked(prepared, :missing, action: "create") }
    relinked = in_the_shop(nil).tap { |prepared| looked(prepared, :missing, shop_id: "gid://shopify/Product/1") }
    unread = in_the_shop(nil)

    [ created, relinked, unread ].each { |prepared| expect([ missing?(prepared), listed?(prepared) ]).to eq([ [ false ], [ false ] ]) }
  end

  it "is one a maintenance run did not find" do
    prepared = in_the_shop("ACTIVE").tap { |product| looked(product, :missing, action: "maintain") }

    expect([ missing?(prepared), listed?(prepared) ]).to eq([ [ true ], [ true ] ])
  end
end
