# One prepared listing for every state a row of the lists can show in its
# column "Shop" (#171), and what a push that did not find the shop's product
# leaves: for the ring, the tabs and "No longer in the shop".
module ShopStatesHelpers
  MISSING_PROBLEM = { "code" => "shop_product_missing", "detail" => "The shop no longer has the product.", "blocks" => true }.freeze

  # A product of the shop, and what the latest push read of it: a status, :missing, or nil for none.
  def in_the_shop(status, origin: "created", at: 2.hours.ago, prepared: nil, **attributes)
    prepared ||= create(:prepared_product, supplier_product: create(:product, :published), state: "ready", eligibility: "eligible", **attributes)
    prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{880_000 + prepared.id}", origin: origin, linked_by: "owner@example.com")
    looked(prepared, status, at: at) if status
    prepared
  end

  # A dry run that looked at the shop's product and read this status, or did not find it (:missing).
  def looked(prepared, status, at: 1.hour.ago, action: "complete", shop_id: prepared.shop_product.shopify_product_id)
    missing = status == :missing
    prepared.shop_pushes.create!(dry_run: true, status: missing ? "blocked" : "planned", action: action, started_by: "owner@example.com", shopify_product_id: shop_id,
                                 product_status: (status unless missing), problems: missing ? [ MISSING_PROBLEM ] : [], finished_at: at)
  end

  # { state => a listing with it }, inside while_creating_drafts for "planned".
  def a_listing_in_every_state
    excluded = [ { "code" => "not_a_statue", "detail" => "…" } ]
    not_in_shop = ->(**attributes) { create(:prepared_product, supplier_product: create(:product, :published), **attributes) }
    {
      "active" => in_the_shop("ACTIVE"), "draft" => in_the_shop("DRAFT"), "archived" => in_the_shop("ARCHIVED", origin: "existing"), "unlisted" => in_the_shop("UNLISTED"), "unread" => in_the_shop(nil),
      "gone" => in_the_shop(:missing), "joined" => not_in_shop.(state: "excluded", hold: "joined"), "excluded" => not_in_shop.(state: "excluded", exclusion_reasons: excluded),
      "paused" => not_in_shop.(state: "ready", hold: "paused"), "none" => not_in_shop.(state: "ready", hold: "stock_only"),
      "preparing" => not_in_shop.(state: "waiting"), "failed" => not_in_shop.(state: "failed"), "review" => not_in_shop.(state: "review"),
      "planned" => ready_unlinked, "waits" => ready_unlinked.tap { |prepared| read_by_run(prepared, blocked: "similar_in_shop") }
    }.transform_values(&:supplier_product).merge("not_prepared" => create(:product, :published))
  end
end

RSpec.configure { |config| config.include ShopStatesHelpers }
