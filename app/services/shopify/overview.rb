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
    # The scheduled run's one attempt to create it as a draft (stage drafts), or nil.
    def scheduled_draft = ScheduledDraft.find_by(prepared_product_id: prepared.id)
    # The scheduled run's one attempt to activate it (stage activate, #29), or nil.
    def scheduled_activation = ScheduledActivation.find_by(prepared_product_id: prepared.id)

    # For a draft the scheduled run created that the shop had as a draft
    # when last read: [when its waiting time ends, why it waits now or nil]
    # (Imports::Automation::ActivationCheck, from the database). nil for
    # every other product, and once an attempt was made.
    def scheduled_activation_outlook
      return unless link&.created? && link.linked_by == Imports::Automation::BY && product_status == "DRAFT" && scheduled_activation.nil?

      check = Imports::Automation::ActivationCheck.new(now: now)
      [ check.due_at(prepared), check.refusal(prepared) ]
    end

    # Why the shop's product still says "In Production" though the supplier
    # has it in stock, and what comes next, in words; or nil (#168;
    # Imports::Automation::PlaceCheck, from the database).
    def released_in_china_outlook
      return @released_in_china_outlook if defined?(@released_in_china_outlook)

      @released_in_china_outlook = (Imports::Automation::PlaceCheck.new(now: now).outlook(prepared) unless gone?)
    end

    def other_statues = @other_statues ||= prepared.other_statues.to_a

    # The latest push that read what the shop has for the product.
    def reading = @reading ||= ShopPush.latest_reading(prepared)
    def matches = @matches ||= Array(reading&.matches).map { |row| ExistingProducts::Match.recorded(row) }
    def pushes = @pushes ||= prepared.shop_pushes.recent.limit(5).to_a
    def latest = pushes.first

    # The status the shop's product had when a push last read it, and when
    # that was. A person may have changed it since: the next reading says.
    def state = @state ||= ShopPush.latest_state(prepared)
    def product_status = state&.status_of(link&.shopify_product_id)
    # Whether the shop no longer had it then (#171): nothing is written to it,
    # and nothing about its status is offered. Reading the shop again is.
    def gone? = link.present? && state&.missing?(link.shopify_product_id) == true

    # Whether activating is asked about at all: only a product the import
    # created is activated by it, one that was active when last read needs
    # nothing, and one the shop no longer has cannot be. Whether the draft may be activated is what the dry run
    # of the activation says.
    def activation_offered? = link&.created? == true && !gone? && product_status != ProductState::ACTIVE

    # { shop product ID => the other prepared product linked to it }
    def taken
      @taken ||= ShopProduct.where(shopify_product_id: matches.map(&:product_id)).where.not(prepared_product_id: prepared.id).pluck(:shopify_product_id, :prepared_product_id).to_h
    end

    def other_statue(match) = other_statues.detect { |other| other.shopify_product_id == match.product_id }
    def linked?(match) = link&.shopify_product_id == match.product_id

    # What a person may say about a product the reading found. The decisions
    # check the same again (Imports::Decisions).
    def linkable?(match) = link.nil? && !prepared.stock_only? && !taken.key?(match.product_id) && other_statue(match).nil?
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

    # The plan as the database gives it now, built once for the page and
    # without a request.
    def plan = @plan ||= ProductPlan.call(prepared, now: now)

    # "Push & activate" (#97; Shopify::PushAndActivate): what it would rest
    # on now, the product's latest push, or why it is not offered.
    def chain = @chain ||= PushAndActivate.offer(prepared, now: now)
    def chain_offered? = released? && configured? && !busy? && chain.offered?
    # After a write that failed or has no known outcome: a person reads the shop first.
    def chain_in_doubt? = released? && chain.refusal == PushAndActivate::DOUBT
    # What the refusal tells a person to do first, where that is one of the
    # page's dry runs: :read (the shop, for a push), :stock or :check (the
    # draft, for its activation).
    def chain_next = (PushAndActivate.next_step(chain.refusal) if released? && configured?)
    # Whether the page says why the button is not offered, beside what the
    # last "Push & activate" came to (outcome, or nil). Not for an active
    # product, which needs no word on why nothing is activated; and not
    # where the outcome sends a person to a dry run itself. Where it names
    # a button to click instead ("Activate", say) and that button is not
    # offered by now, the page says why and what to do.
    def chain_refusal_said?(outcome)
      refusal = chain.refusal
      return false if refusal.blank? || refusal == PushAndActivate::ACTIVE

      # (An outcome that ends in the refusal itself has said it.)
      outcome.nil? || (PushAndActivate.next_step(outcome).nil? && !outcome.include?(refusal))
    end

    def chain_under_way = pending.detect(&:combined?)

    # [the number of the step under way, its words], for a request under way.
    def chain_step
      request = chain_under_way or return nil
      made = prepared.shop_pushes.where("id > ?", request.confirms_id).order(:id).last
      number = PushAndActivate.step(request, made)
      [ number, PushAndActivate::STEPS.fetch(number - 1) ]
    end

    # What the last "Push & activate" came to, while the run it ended with
    # is still the product's latest push: [the sentence, that push].
    def chain_outcome
      request = requests.detect { |asked| asked.combined? && asked.finished? }
      return nil unless request&.shop_push_id && request.shop_push_id == latest&.id

      [ PushAndActivate.outcome(request, latest, refusal: chain.refusal), latest ]
    end

    # Whether a push still shows the product as it is: no decision about
    # the product after it, and the digest of the plan where it recorded one.
    def current?(push)
      return false if prepared.decisions.where("created_at >= ?", push.created_at).exists?

      push.plan_digest.nil? || push.plan_digest == plan.digest
    end

    # What stands in the way by the latest push, while that still shows the
    # product as it is (#97): the page links each to where it is settled.
    def in_the_way
      @in_the_way ||= latest&.blocked? && current?(latest) ? latest.blockers : []
    end

    # The stock (docs/SHOPIFY.md, "Stock"), from the database: one row per
    # variant of the shop's product.
    def stock_rows = @stock_rows ||= (link ? Stock::Status.rows(link.shop_variants, now: now) : [])
    def stock_purchases
      @stock_purchases ||= Purchase.where(shop_variant_id: stock_rows.map { |row| row.variant.id }).includes(:shop_variant).order(purchased_on: :desc, id: :desc).to_a
    end

    # The variants of a product the shop had whose stock is still the shop's.
    def take_over_rows = (link&.existing? ? stock_rows.reject(&:managed?) : [])

    # The variants of a product the shop had whose stock can be given back (Imports::Decisions#give_stock_back).
    def give_back_rows = (link&.existing? ? stock_rows.select { |row| row.managed? && !row.variant.giving_back? } : [])

    # The variants of a product taken in for its stock that lost their pair
    # with the listing, and the listing's variants they may be paired with.
    def pair_again = @pair_again ||= OlderProducts::PairAgain.new(prepared)
    def lost_pairs = @lost_pairs ||= (link ? pair_again.lost : [])
    def free_listed = @free_listed ||= pair_again.free

    # { prepared variant ID => the variant of the supplier's listing it is paired with }
    def listed_variants
      @listed_variants ||= PreparedVariantSource.where(role: "base", prepared_variant_id: stock_rows.map { |row| row.variant.prepared_variant_id }).includes(:product_variant).to_h { |source| [ source.prepared_variant_id, source.product_variant ] }
    end

    # The variants whose pair a person may release (Imports::Decisions#release_pair).
    def paired_rows = (prepared.stock_only? ? stock_rows.select { |row| listed_variants.key?(row.variant.prepared_variant_id) } : [])

    # Whether such a variant follows an earlier listing once it is released: it stayed there at a join (#170).
    def earlier_once_released?(row) = pair_again.left_once_released?(row.variant, listed_variants.fetch(row.variant.prepared_variant_id))

    # What StoreMate says, by the export in use or the reading of its API
    # (docs/SHOPIFY.md, "StoreMate's export"), or nil, and what it says about a variant (nil where it names
    # no purchase of it): the units a person may state at the take-over.
    def export = (@export ||= [ Stock::Storemate::Holdings.current ]).first
    def holding(row) = export&.for(row.variant)

    # Taking over rests on a reading of each of them at the location the
    # import keeps the stock at, made within Preview::MAX_AGE.
    def take_over_ready?
      location = References.latest.stock_location&.shop_id
      take_over_rows.all? { |row| !row.available.nil? && row.variant.location_id == location && row.variant.shop_read_at && row.variant.shop_read_at >= now - Preview::MAX_AGE }
    end

    # The supplier's listing is closed or gone: the stock rule gives the
    # owner's own units, otherwise 0, and the next run of keeping the stock
    # writes it (owner, 2026-12-11, confirmed 2026-12-13).
    # Not a variant that stayed with an earlier listing (#170): the product's own is another by now.
    def listing_closed? = link.present? && supply_states.any? { |variant, state| state.closed? && !Imports::Successors::Join.left?(variant.variant_key, prepared.supplier_product&.id) }

    # The open proposals of a successor listing that hold the stock of a
    # listing that closed or sold out (Stock::SupplierState#successor_proposed,
    # SuccessorCandidate#holds_stock?), for a link to their panels.
    def successor_holds
      return [] unless link.present? && supply_states.values.any?(&:successor_proposed)

      @successor_holds ||= SuccessorCandidate.open.where(prepared_product_id: prepared.id).order(:id).select(&:holds_stock?)
    end

    # { active prepared variant => Stock::SupplierState }
    def supply_states
      @supply_states ||= prepared.active_variants.to_a.then do |variants|
        states = Stock::Supply.new(now: now).for(variants)
        variants.index_with { |variant| states.fetch(variant.id) }
      end
    end

    # The discounts (docs/SHOPIFY.md, "Discounts"), from the database: one
    # row per paired variant of the shop's product, whoever keeps its stock,
    # with its open discount and the regular price as far as the database
    # knows it: the one a run recorded once it wrote the discount, else the
    # prepared price of a product the import created. A product the shop
    # had has none before a run read the shop's price.
    DiscountRow = Data.define(:variant, :discount, :regular) do
      # created: whether the import created the variant's product. The list of all discounts asks it too (Admin::DiscountList).
      def self.of(variant, discount, created:)
        new(variant: variant, discount: discount, regular: discount&.known_regular || (variant.prepared_variant.price_eur if created))
      end

      def sku = variant.sku || variant.shopify_variant_id
      # The price the discount leaves, where the regular price is known.
      def sale = (regular - discount.amount_eur if discount && regular)
    end

    def discount_day = FeedSettings.business_day(now)

    def discount_rows
      @discount_rows ||= begin
        variants = stock_rows.map(&:variant)
        open = Discount.not_closed.where(shop_variant_id: variants.map(&:id)).index_by(&:shop_variant_id)
        variants.map { |variant| DiscountRow.of(variant, open[variant.id], created: link&.created?) }
      end
    end

    # The product's latest closed discounts.
    def closed_discounts
      @closed_discounts ||= Discount.closed.where(shop_variant_id: stock_rows.map { |row| row.variant.id }).includes(:shop_variant).order(closed_at: :desc, id: :desc).limit(5).to_a
    end

    def admin_url(product_id) = self.class.admin_url(product_id, domain)

    # The page of a product in the shop's admin, for a person to look at:
    # here and in the daily report. nil without the shop's domain.
    def self.admin_url(product_id, domain = FeedSettings.shopify_shop_domain)
      number = product_id.to_s[/\Agid:\/\/shopify\/Product\/(\d+)\z/, 1]
      "https://#{domain}/admin/products/#{number}" if number && domain
    end
  end
end
