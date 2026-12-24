module Admin
  # The page "Take in for the stock" of "Shop inventory" (#51;
  # docs/SHOPIFY.md, "Taken in for the stock"): the shop's older products the
  # supplier still lists, and the two things a person does for them, for the
  # ticked ones of a page: ask for the listings' pages, and take the products
  # in with the pairs the page shows. The page is the confirmation: it shows
  # every pair, and each stage has one button.
  #
  # The page reads the database only (Admin::InventoryList,
  # OlderProducts::TakeIns). Its actions write stock_take_ins
  # (OlderProducts::TakeInRequests), and the second queues StockTakeInJob,
  # which reads the shop by queries. Nothing here writes to the shop, takes
  # a stock over, asks a model or the supplier.
  class StockTakeInsController < BaseController
    PER_PAGE = 50
    NOTHING = "Nothing was ticked, so nothing was done.".freeze

    def show
      @list = InventoryList.new({})
      @take_ins = take_ins(@list)
      @stage = OlderProducts::TakeIns::STAGES.find { |stage| stage == text_param(:stage) } || first_stage
      rows = @take_ins.at(@stage)
      pages = [ (rows.size / PER_PAGE.to_f).ceil, 1 ].max
      number = text_param(:page).to_i.clamp(1, pages)
      @rows = rows.slice((number - 1) * PER_PAGE, PER_PAGE).to_a
      @pagination = { page: number, pages: pages, total: rows.size, per_page: PER_PAGE }
      @held = Shopify::ListingReading.held_back(@list.comparison.catalogue.supplier)&.code if waiting?
      @taken_in = PreparedProduct.where(hold: "stock_only").where.associated(:shop_product)
      @kept = @taken_in.where(id: ShopVariant.managed.joins(:shop_product).select("shop_products.prepared_product_id")).count
    end

    def read
      answer(requests.read(seen), "to_read") do |saved|
        "Asked for #{saved == 1 ? 'the page of 1 listing' : "the pages of #{saved} listings"}. The hourly synchronisation reads them in portions; the page shows each one once it is read."
      end
    end

    def confirm
      return redirect_to(admin_shop_inventory_take_ins_path, alert: ShopInventoryController::NOT_CONFIGURED) unless FeedSettings.shopify_configured?

      stage = text_param(:stage) == "to_pair" ? "to_pair" : "to_confirm"
      result = requests.confirm(seen, choices)
      StockTakeInJob.perform_later(result.saved.map(&:id), FeedSettings.shopify_shop_domain) if result.saved.any?
      answer(result, stage) do |saved|
        "Taking in #{helpers.pluralize(saved, 'product')}… The app reads #{saved == 1 ? 'it' : 'each'} in the shop once more and links it. Nothing is written to the shop. A product that is done stands under “Taken in”."
      end
    end

    private

    def take_ins(list) = OlderProducts::TakeIns.new(list.still_listed, supplier: list.comparison.catalogue.supplier)
    def requests = OlderProducts::TakeInRequests.new(by: current_admin.email) { take_ins(InventoryList.new({})) }

    def waiting? = %w[to_read asked].any? { |stage| @take_ins.counts.fetch(stage).positive? }

    # What waits for a person first.
    def first_stage = OlderProducts::TakeIns::STAGES.find { |stage| @take_ins.counts.fetch(stage).positive? } || OlderProducts::TakeIns::STAGES.first

    # { the shop's ID of a product => the signature its row had }, of the ticked rows of a page.
    def seen
      ticked = strings(params[:take]).select { |_, value| value == "1" }.keys
      strings(params[:seen]).slice(*ticked).first(PER_PAGE).to_h.transform_keys { |number| ShopProduct.gid(number) }
    end

    # { the shop's ID of a product => { the shop's ID of a variant => what was chosen } }
    def choices
      return {} unless params[:pair].is_a?(ActionController::Parameters)

      params[:pair].to_unsafe_h.select { |number, given| number.match?(/\A\d+\z/) && given.is_a?(Hash) }.to_h do |number, given|
        [ ShopProduct.gid(number), given.select { |id, value| id.match?(/\A\d+\z/) && value.is_a?(String) }.transform_keys { |id| "gid://shopify/ProductVariant/#{id}" } ]
      end
    end

    def strings(given)
      return {} unless given.is_a?(ActionController::Parameters)

      given.to_unsafe_h.select { |number, value| number.match?(/\A\d+\z/) && value.is_a?(String) }
    end

    def answer(result, stage)
      EventLog.info("stock.take_ins_asked", admin: current_admin.id, stage: stage, saved: result.saved.size, changed: result.changed, refused: result.refused.size)
      back = admin_shop_inventory_take_ins_path(stage: stage, page: text_param(:page))
      parts = [
        (yield(result.saved.size) if result.saved.any?),
        ("#{helpers.pluralize(result.changed, 'product')} left alone: what the page showed had changed by then. Look again and tick once more." if result.changed.positive?),
        *result.refused.first(4).map { |row, why| "“#{row.group.title.truncate(80)}” was left alone: #{StockTakeInsHelper::BAD_CHOICES.fetch(why)}" },
        ("#{result.refused.size - 4} more were left alone for such a reason." if result.refused.size > 4)
      ].compact
      return redirect_to(back, notice: NOTHING) if parts.empty?

      redirect_to back, **{ (result.changed.positive? || result.refused.any? ? :alert : :notice) => parts.join(" ") }
    end
  end
end
