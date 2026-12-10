module Shopify
  # What the admin interface shows about a prepared product and the shop
  # (docs/SHOPIFY.md, "In the admin interface"): the link, the products of
  # the shop the latest reading found and what was decided about them, the
  # latest pushes and what was asked for. It reads the database and nothing
  # else; the shop is read by jobs, and this shows what they recorded.
  class Overview
    attr_reader :prepared, :now

    def initialize(prepared, now: Time.current)
      @prepared = prepared
      @now = now
    end

    def configured? = FeedSettings.shopify_configured?
    def domain = FeedSettings.shopify_shop_domain
    def link = prepared.shop_product
    def other_statues = @other_statues ||= prepared.other_statues.to_a

    # The latest push that read what the shop has for the product.
    def reading = @reading ||= ShopPush.latest_reading(prepared)
    def matches = @matches ||= Array(reading&.matches).map { |row| ExistingProducts::Match.recorded(row) }
    def pushes = @pushes ||= prepared.shop_pushes.recent.limit(5).to_a
    def latest = pushes.first

    # The status the shop's product had when a push last read it, and when
    # that was. A person may have changed it since: the next reading says.
    def state = @state ||= ShopPush.latest_state(prepared)
    def product_status = (state.product_status if state && state.shopify_product_id == link&.shopify_product_id)

    # Whether activating is asked about at all: only a product the import
    # created is activated by it, and one that was active when last read
    # needs nothing. Whether the draft may be activated is what the dry run
    # of the activation says.
    def activation_offered? = link&.created? == true && product_status != ProductState::ACTIVE

    # { shop product ID => the other prepared product linked to it }
    def taken
      @taken ||= ShopProduct.where(shopify_product_id: matches.map(&:product_id)).where.not(prepared_product_id: prepared.id).pluck(:shopify_product_id, :prepared_product_id).to_h
    end

    def other_statue(match) = other_statues.detect { |other| other.shopify_product_id == match.product_id }
    def linked?(match) = link&.shopify_product_id == match.product_id

    # What a person may say about a product the reading found. The decisions
    # check the same again (Imports::Decisions).
    def linkable?(match) = link.nil? && !taken.key?(match.product_id) && other_statue(match).nil?
    def declarable?(match) = !linked?(match) && other_statue(match).nil?

    def requests = @requests ||= prepared.shop_push_requests.recent.limit(5).to_a
    def pending = requests.select { |request| request.pending?(now) }
    def interrupted = requests.select { |request| request.interrupted?(now) }
    def unclaimed = requests.select { |request| request.unclaimed?(now) }
    def busy? = pending.any?

    # Whether the admin interface may push at all (SHOPIFY_ADMIN_PUSH_ENABLED).
    def released? = FeedSettings.shopify_admin_push_enabled?

    # The latest push when it is a dry run: what a write would rest on.
    def preview = (latest if latest&.dry_run?)

    # Why no write is offered from the latest dry run, as a sentence; nil when
    # one is. The plan is built again from the database for it.
    def push_refusal
      return @push_refusal if defined?(@push_refusal)

      @push_refusal = Preview.refusal_with_plan(preview, prepared, now: now)
    end

    def pushable? = released? && configured? && !busy? && push_refusal.nil?

    # The page of the product in the shop's admin, for a person to look at.
    def admin_url(product_id)
      number = product_id.to_s[/\Agid:\/\/shopify\/Product\/(\d+)\z/, 1]
      "https://#{domain}/admin/products/#{number}" if number && domain
    end
  end
end
