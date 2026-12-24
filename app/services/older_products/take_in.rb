module OlderProducts
  # Takes one product in for its stock as a person confirmed it (#51;
  # docs/SHOPIFY.md, "Taken in for the stock"): StockTakeInJob calls it once
  # per confirmed row of stock_take_ins.
  #
  # The page showed a reading of the shop that may be hours old. What is
  # linked rests on none of it: the product is read here, by queries, and
  # where its title, its variants, their SKUs or their options are not what
  # the page showed, nothing is linked and the row says so. The same where
  # the listing's variants, their options or scales changed. Then the decision
  # (Imports::Decisions#take_in_for_stock) makes the prepared product, the
  # hold, the link and the pairs in one transaction, or none of them.
  class TakeIn
    def initialize(ask, client:)
      @ask = ask
      @client = client
    end

    # Returns the row, finished: taken_in, or refused with the problem.
    def call
      return @ask unless @ask.confirmed?

      problem = begin
        take_in
      rescue Imports::Busy
        "busy"
      rescue Imports::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
        EventLog.warn("stock.take_in_refused", take_in: @ask.id, error: e.class.name)
        "not_possible"
      rescue Shopify::Error, Http::Error => e
        EventLog.error("stock.take_in_not_asked", take_in: @ask.id, error: e.class.name)
        "shop_not_asked"
      rescue StandardError => e
        # Nothing foreseen: the row says it was not done, and the others of the job go on.
        EventLog.error("stock.take_in_failed", take_in: @ask.id, error: e.class.name)
        "not_possible"
      end
      problem ? @ask.finish!("refused", problem: problem) : @ask.finish!("taken_in")
      @ask
    end

    private

    # nil once it is done, else the problem (StockTakeIn::PROBLEMS).
    def take_in
      listing = Product.find_by(supplier_id: @ask.supplier_id, external_id: @ask.card_external_id)
      return "listing_gone" if listing.nil? || listing.delisted?
      return "listing_changed" unless TakeIns.listed(listing) == @ask.shown["listing"]

      state = Shopify::ProductState.read(@ask.shopify_product_id, client: @client) or return "shop_missing"
      variants = state.variants.index_by { |variant| variant["id"] }
      found = TakeIns.variants(variants.values.map { |variant| variant.values_at("id", "sku", "options") })
      return "shop_changed" unless state.title == @ask.product_title && found == @ask.shown["shop"]

      pairs = @ask.pairs.map { |id, key| { id: id, item: variants.fetch(id)["inventory_item_id"], sku: variants.fetch(id)["sku"], key: key } }
      PreparedProduct.transaction do
        prepared = Imports::Intake.call(listing)
        Imports::Decisions.new(prepared, by: @ask.requested_by).take_in_for_stock(@ask.shopify_product_id, title: state.title, pairs: pairs)
      end
      nil
    end
  end
end
