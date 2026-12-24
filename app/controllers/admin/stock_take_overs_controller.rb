module Admin
  # The page "Take the stock over" of "Shop inventory" (#51;
  # docs/SHOPIFY.md, "Taking over many"): the products that were taken in
  # and whose stock is still the shop's, 50 a page, and one button for the
  # ticked ones. The page is the confirmation: per variant it shows what the
  # shop has, the units proposed as the owner's own, what the supplier says
  # and what the stock rule makes of it.
  #
  # It reads the database only (OlderProducts::TakeOvers; and the page's list
  # for a remark on a variant the shop sells without counting, which a
  # take-over does not rest on). "read" queues a
  # reading of the shop's numbers by queries (StockReconciliationJob);
  # "create" records the take-overs (OlderProducts::TakeOverRequests). Neither
  # writes to the shop: the scheduled run does within its limits, or a
  # person's maintenance run.
  class StockTakeOversController < BaseController
    PER_PAGE = 50
    NOTHING = "Nothing was ticked, so nothing was done.".freeze
    NOT_CONFIGURED = "The shop cannot be read: Shopify is not set up. Look at the page “Settings”.".freeze
    # How long the page looks for the numbers it asked for.
    WAIT = 2.minutes
    # How many names a message lists.
    NAMED = 4

    def show
      @take_overs = OlderProducts::TakeOvers.new
      rows = @take_overs.rows
      pages = [ (rows.size / PER_PAGE.to_f).ceil, 1 ].max
      number = text_param(:page).to_i.clamp(1, pages)
      @rows = rows.slice((number - 1) * PER_PAGE, PER_PAGE).to_a
      @pagination = { page: number, pages: pages, total: rows.size, per_page: PER_PAGE }
      @without_stock = InventoryList.new({}).selling_without_stock(@rows.flat_map { |row| row.lines.map { |line| line.variant.shopify_variant_id } })
      @reading = reading?
      @listings = Stock::SupplierCheck.managed_listings.size
    end

    def read
      return redirect_to(back_path, alert: NOT_CONFIGURED) unless FeedSettings.shopify_configured?

      StockReconciliationJob.perform_later(awaiting: true)
      redirect_to back_path(asked: Time.current.to_i), notice: "Reading the shop's numbers of these products… Nothing is written to the shop."
    end

    def create
      result = OlderProducts::TakeOverRequests.new(by: current_admin.email).call(seen, units)
      EventLog.info("stock.take_overs", admin: current_admin.id, saved: result.saved.size, changed: result.changed.size, refused: result.refused.size)
      parts = [ saved_text(result.saved), changed_text(result.changed), *refused_texts(result.refused) ].compact
      return redirect_to(back_path, notice: NOTHING) if parts.empty?

      redirect_to back_path, **{ (result.changed.any? || result.refused.any? ? :alert : :notice) => parts.join(" ") }
    end

    private

    def reading?
      asked = text_param(:asked).to_i
      asked.positive? && Time.current - Time.zone.at(asked) < WAIT && @take_overs.counts.fetch("to_read").positive?
    end

    def back_path(**query) = admin_shop_inventory_take_overs_path(page: text_param(:page), **query)

    def saved_text(saved)
      return if saved.empty?

      "The app keeps the stock of #{helpers.pluralize(saved.size, 'product')} from now on. Nothing is written to the shop yet. #{helpers.take_over_writer_text}"
    end

    def changed_text(changed)
      return if changed.empty?

      "#{helpers.pluralize(changed.size, 'product')} left alone, because what the page showed had changed by then: #{names(changed)}. Look again and tick once more."
    end

    def refused_texts(refused)
      texts = refused.first(NAMED).map { |row, why| "“#{row.title.truncate(80)}” was left alone: #{why}" }
      texts << "#{refused.size - NAMED} more were left alone for such a reason." if refused.size > NAMED
      texts
    end

    def names(titles)
      [ *titles.first(NAMED).map { |title| "“#{title.truncate(80)}”" }, ("#{titles.size - NAMED} more" if titles.size > NAMED) ].compact.to_sentence
    end

    # { the shop's ID of a product => the signature its row had }, of the ticked rows of a page.
    def seen
      ticked = strings(params[:take]).select { |_, value| value == "1" }.keys
      strings(params[:seen]).slice(*ticked).first(PER_PAGE).to_h.transform_keys { |number| ShopProduct.gid(number) }
    end

    # { the shop's ID of a product => { shop_variants.id => what was typed } }
    def units
      return {} unless params[:units].is_a?(ActionController::Parameters)

      params[:units].to_unsafe_h.select { |number, given| number.match?(/\A\d+\z/) && given.is_a?(Hash) }.to_h do |number, given|
        [ ShopProduct.gid(number), given.select { |id, value| id.match?(/\A\d+\z/) && value.is_a?(String) } ]
      end
    end

    def strings(given)
      return {} unless given.is_a?(ActionController::Parameters)

      given.to_unsafe_h.select { |number, value| number.match?(/\A\d+\z/) && value.is_a?(String) }
    end
  end
end
