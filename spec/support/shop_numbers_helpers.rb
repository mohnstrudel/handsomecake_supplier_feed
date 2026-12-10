# Supplier listings and prepared products in every state the shop's numbers
# on the dashboard tell apart (Admin::ShopNumbers): prepared or not, every
# state of a prepared product, linked to the shop or not, and every outcome
# of a latest push, dry runs included.
module ShopNumbersHelpers
  # name => [ state, origin of the link, pushes from the oldest: [ status, product status ] ]
  SHOP_STATES = {
    fresh: [ "new", nil, [] ],
    waiting: [ "waiting", nil, [] ],
    failing: [ "failed", nil, [] ],
    reviewed: [ "review", "existing", [ [ "incomplete", "DRAFT" ] ] ],
    ready_new: [ "ready", nil, [ [ "planned", nil ] ] ],
    ready_blocked: [ "ready", nil, [ [ "blocked", nil ] ] ],
    created: [ "ready", "created", [ [ "planned", "DRAFT" ], [ "done", "ACTIVE" ] ] ],
    blocked_now: [ "ready", "existing", [ [ "planned", "ACTIVE" ], [ "blocked", nil ] ] ],
    refused: [ "review", "created", [ [ "failed", "DRAFT" ] ] ],
    excluded_linked: [ "excluded", "existing", [] ],
    excluded_alone: [ "excluded", nil, [] ],
    # The latest reading was of the product the link named before.
    relinked: [ "review", "existing", [ [ "planned", "ACTIVE", "gid://shopify/Product/7999" ] ] ],
    # The listing is delisted; the product is still in the shop.
    delisted_linked: [ "ready", "existing", [ [ "planned", "ARCHIVED" ] ] ]
  }.freeze
  WRITES = %w[done incomplete failed].freeze

  # { name => prepared product }, and the listings :unprepared and :gone
  # (delisted). Each push is a minute later than the one before.
  def shop_in_every_state(now: Time.current)
    pushed_at = now - 1.hour
    world = { unprepared: create(:product, :published), gone: create(:product, :published, delisted_at: now - 1.day) }
    SHOP_STATES.each_with_index do |(name, (state, origin, pushes)), index|
      listing = create(:product, :published, delisted_at: (now - 1.day if name == :delisted_linked))
      prepared = create(:prepared_product, supplier_product: listing, state: state)
      link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{7000 + index}", origin: origin, linked_by: "owner@example.com") if origin
      pushes.each do |status, product_status, read_id|
        pushed_at += 1.minute
        write = WRITES.include?(status)
        prepared.shop_pushes.create!(dry_run: !write, status: status, action: ("complete" if write), started_by: "owner@example.com",
                                     shopify_product_id: read_id || link&.shopify_product_id, product_status: product_status, finished_at: pushed_at)
      end
      world[name] = prepared
    end
    world
  end
end

RSpec.configure { |config| config.include ShopNumbersHelpers }
