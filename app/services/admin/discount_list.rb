module Admin
  # Every discount a person entered (#16; docs/SHOPIFY.md, "Discounts"):
  # what the page "Discounts" reads, from the database alone. It writes
  # nothing and asks nobody.
  #
  #   list = Admin::DiscountList.new({ "state" => "over" })
  #   list.state_counts   # { "running" => 3, … }: what a click on each tab lists
  #   list.page(1)        # [ Row ], the page asked for
  #
  # It has no rule of its own. What a discount is on a day says
  # Discount#state, whether a run would write something Discount#run_due?,
  # why the scheduled run leaves it Imports::Automation::PriceCheck, and what
  # stopped it the note a run left (Discounts::Policy::STOPS).
  #
  # The open discounts are few, at most one per variant, and are sorted here;
  # the closed ones only grow, and of them the times are read, and the rows of
  # the page. The number of queries does not depend on either, but for the
  # plan of each discount the next run would write (#plan_refusal).
  class DiscountList
    PER_PAGE = 50
    # The tabs, each with its words. "Needs you" cuts across the others.
    STATE_WORDS = { "running" => "Running", "waiting" => "Waiting", "needs_you" => "Needs you", "over" => "Over, still in the shop", "ended" => "Ended" }.freeze
    # The tab of each of Discount::STATES.
    TABS = { "in_shop" => "running", "waiting" => "waiting", "over_in_shop" => "over", "lapsed" => "ended", "closed" => "ended" }.freeze
    # The order of the open ones, after those that need a person.
    ORDER = %w[over waiting running].freeze
    # Sorts after every last day.
    NO_LAST_DAY = Date.new(9999, 12, 31)

    # What a run notes where it leaves a discount alone.
    STOPS = (Discounts::Policy::STOPS + [ Discount::VARIANT_MISSING ]).freeze
    TOO_LARGE = "discount_not_below_price".freeze
    # What a run would do, by the tab.
    DOES = { "over" => "puts the regular price back", "waiting" => "puts it into the shop", "running" => "writes the new price" }.freeze
    # Why the scheduled run waits with a product, where that ends without anybody doing something for it.
    BY_ITSELF = %w[person_at restless].freeze

    # What happens next with a discount. person: whether somebody has to do
    # something. label: what a run called it, where one did. sentence:
    # PlainWords::Sentence. found_at: when the run that found it looked.
    Next = Data.define(:person, :sentence, :label, :found_at) do
      def initialize(person:, sentence:, label: nil, found_at: nil) = super
      def person? = person
    end

    # price: Shopify::Overview::DiscountRow, the regular price and what the
    # discount leaves. state: Discount#state. to_do: Next, or nil.
    Row = Data.define(:discount, :state, :price, :to_do) do
      def variant = discount.shop_variant
      def prepared = variant.shop_product.prepared_product
      # The shop has it with another amount than the one entered since.
      def changes?(day) = state == "in_shop" && !discount.unanswered? && discount.run_due?(day)
    end

    # How many discounts run now, for the link on the page "Products": the number on the tab "Running".
    def self.running(day = FeedSettings.business_day) = Discount.not_closed.to_a.count { |discount| TABS.fetch(discount.state(day)) == "running" }

    attr_reader :state, :pagination, :today

    def initialize(params = {}, now: Time.current)
      state = params.to_h["state"]
      @state = state if STATE_WORDS.key?(state)
      @now = now
      @to_do = {}
      @today = FeedSettings.business_day(now)
    end

    # { tab => how many discounts a click on it lists }
    def state_counts
      @state_counts ||= STATE_WORDS.keys.index_with { |name| ids_on(name).size }
    end

    def total = ids_on(nil).size

    # The list's address as the value it took leaves it.
    def query = { "state" => @state }.compact

    # Whether the scheduled run writes discounts now, by the reader the pages ask.
    def by_itself?
      return @by_itself if defined?(@by_itself)

      @by_itself = Imports::Automation::Mode.current.writes.include?(:prices)
    end

    def page(number)
      page = Page.of(number, total: ids_on(@state).size, per_page: PER_PAGE)
      @pagination = page.to_h
      rows(page.cut(ids_on(@state)))
    end

    private

    # The IDs on a tab, nil for all of them, in the order of the list: what
    # needs a person first, then by the tab and the last day, the soonest
    # first; then the ended ones, the latest first.
    def ids_on(tab)
      case tab
      when nil then going.map(&:id) + ended
      when "ended" then ended
      when "needs_you" then going.select { |discount| to_do(discount)&.person? }.map(&:id)
      else going.select { |discount| tab_of(discount) == tab }.map(&:id)
      end
    end

    def tab_of(discount) = TABS.fetch(discount.state(today))

    # The open discounts, with what the rules ask of their product and variant.
    def unclosed
      @unclosed ||= Discount.not_closed.joins(shop_variant: { shop_product: :prepared_product }).order(:id)
                        .select("discounts.*", "prepared_products.id AS prepared_id", "prepared_products.hold AS hold", "shop_variants.managed_since AS managed_since",
                                "COALESCE(shop_variants.sku, shop_variants.shopify_variant_id) AS variant_label").to_a
    end

    def going
      @going ||= unclosed.reject { |discount| tab_of(discount) == "ended" }.sort_by do |discount|
        [ to_do(discount)&.person? ? 0 : 1, ORDER.index(tab_of(discount)), discount.ends_on || NO_LAST_DAY, discount.id ]
      end
    end

    # The closed ones, and those that were over before a run wrote them.
    def ended
      @ended ||= begin
        lapsed = unclosed.select { |discount| tab_of(discount) == "ended" }.map { |discount| [ discount.over_from, discount.id ] }
        closed = Discount.closed.pluck(:closed_at, :id).map { |time, id| [ FeedSettings.business_day(time), id ] }
        (lapsed + closed).sort.reverse.map(&:last)
      end
    end

    def rows(ids)
      found = Discount.where(id: ids).includes(shop_variant: [ :prepared_variant, { shop_product: { prepared_product: :sources } } ]).index_by(&:id)
      ids.filter_map { |id| found[id] }.map do |discount|
        state = discount.state(today)
        Row.new(discount: discount, state: state, price: price(discount, state), to_do: (to_do(discount) if TABS.fetch(state) != "ended"))
      end
    end

    # What was over before a run wrote it never had a regular price: today's says nothing about then.
    def price(discount, state)
      variant = discount.shop_variant
      return Shopify::Overview::DiscountRow.new(variant: variant, discount: discount, regular: nil) if TABS.fetch(state) == "ended" && !discount.written?

      Shopify::Overview::DiscountRow.of(variant, discount, created: variant.shop_product.created?)
    end

    # --- what happens next -----------------------------------------------------------

    # Asked of the discounts of #unclosed, which have their product's values;
    # the rows of a page take the answer from here.
    def to_do(discount)
      @to_do.fetch(discount.id) { @to_do[discount.id] = gone(discount) || stopped(discount) || in_doubt(discount) || (due(discount) if discount.run_due?(today)) }
    end

    # No run can write a product the shop no longer has: the discount is closed on its page (Imports::Decisions#end_discount).
    def gone(discount)
      person("The shop no longer has this product, so no run can end its discount.", "Open the product and press \"End the discount\".") if missing.include?(discount.prepared_id)
    end

    def missing = @missing ||= ShopProduct.missing.where(prepared_product_id: unclosed.map(&:prepared_id)).pluck(:prepared_product_id).to_set

    # The latest run that looked at the discounts left this one alone.
    def stopped(discount)
      look = looks[discount.prepared_id]
      return if look.nil? || look.created_at < discount.created_at

      note = look.notes.detect { |found| STOPS.include?(found["code"]) && found["detail"].to_s.start_with?("#{discount.variant_label}: ") }
      return if note.nil? || (note["code"] == TOO_LARGE && settled?(discount, look))

      finding = PlainWords::Pushes.call([ note ], prepared: nil).first
      Next.new(person: true, sentence: finding.sentences.first, label: finding.label, found_at: look.created_at)
    end

    # What was too large is settled here, by another amount or by the end,
    # which does not ask how large it is (Discounts::Policy). The other stops
    # are settled in the shop, and only the next look shows it.
    def settled?(discount, look) = look.created_at < discount.updated_at || discount.state(today) == "over_in_shop"

    def looks
      @looks ||= ShopPush.latest_of(ShopPush.looked_at_discounts.where(prepared_product_id: unclosed.map(&:prepared_id)))
                         .select(:id, :prepared_product_id, :problems, :created_at).index_by(&:prepared_product_id)
    end

    def in_doubt(discount)
      return unless doubts.include?(discount.prepared_id)

      person("#{Imports::Automation::PriceCheck::LABELS.fetch('prices_in_doubt').upcase_first}: the app cannot tell whether its last change worked.", PlainWords.write_stock)
    end

    def doubts = @doubts ||= check.in_doubt.to_set

    # A run would write something: whether the scheduled run does, or a person has to start one.
    def due(discount)
      if discount.hold == "stock_only" && discount.managed_since.nil?
        return person("This product was taken in for its stock only, and its stock is not taken over: no run writes its discount.", "Take the stock over first.")
      end
      does = discount.unanswered? ? "reads whether it arrived" : DOES.fetch(tab_of(discount))
      lost = "The shop did not answer the last write. " if discount.unanswered?
      return person("#{lost}No scheduled run #{does} now.", PlainWords.write_stock) unless by_itself?

      refusal = verdicts[discount.prepared_id] || plan_refusal(discount)
      return by_itself("#{lost}A scheduled run #{does} by itself, usually within the hour.") if refusal.nil?

      BY_ITSELF.include?(refusal.code) ? by_itself(refusal.detail) : person(refusal.detail)
    end

    # What only the product's whole plan says, and what holds this discount
    # while another of the product ends. It builds a plan, so it is asked of
    # those that go into the shop now and that nothing else holds: few, as the
    # next run writes them.
    def plan_refusal(discount)
      return if tab_of(discount) == "over"

      check.discount_refusal(PreparedProduct.find(discount.prepared_id), discount)
    end

    # { prepared product => why the scheduled run leaves its prices now, or nil }
    def verdicts = @verdicts ||= check.verdicts.to_h { |item, refusal| [ item.prepared_id, refusal ] }

    def check = @check ||= Imports::Automation::PriceCheck.new(now: @now)
    def person(says, todo = nil) = Next.new(person: true, sentence: PlainWords::Sentence.new(says: says, todo: todo))
    def by_itself(says) = Next.new(person: false, sentence: PlainWords::Sentence.new(says: says))
  end
end
