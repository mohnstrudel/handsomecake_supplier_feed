module OlderProducts
  # The variants of a product taken in for its stock (#51) that are not paired
  # with the supplier's listing any more, and what each may be paired with
  # again (docs/SHOPIFY.md, "What the supplier says"). The supplier's row of a
  # variant goes when a reading of the listing no longer shows it, and the
  # pair with it; a row that comes back is a new one, and nothing prepares
  # such a product, so nothing else would pair it again.
  #
  # From the database alone; Imports::Decisions#pair_again writes the pair.
  class PairAgain
    # Pairs by code what is certain, of every product: Imports::Automation::Maintenances
    # calls it before it asks what is due. Returns how many variants it paired.
    def self.call(by:, now: Time.current)
      ids = ShopVariant.where.not(prepared_variant_id: paired.select(:prepared_variant_id)).select(:shop_product_id)
      PreparedProduct.where(hold: "stock_only", id: ShopProduct.where(id: ids).select(:prepared_product_id)).order(:id).sum do |prepared|
        next 0 if Imports::Automation.person_at?(prepared, now: now)

        new(prepared).lost.count { |variant| (listed = new(prepared).certain(variant)) && Imports::Decisions.new(prepared, by: by).pair_again(variant, key: listed.variant_key) }
      rescue Imports::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
        # Somebody works on it, or it changed just now: the next run looks again.
        EventLog.info("stock.not_paired_again", prepared_product: prepared.id, error: e.class.name)
        0
      end
    end

    # The pairs that count. Not those of a new listing's own preparation that
    # was joined into another product (#170): that product reads the listing
    # now, and the joined one offers nothing.
    def self.paired = PreparedVariantSource.where(role: "base").joins(prepared_variant: :prepared_product).where("prepared_products.hold IS DISTINCT FROM 'joined'")

    def initialize(prepared)
      @prepared = prepared
      @listing = prepared.supplier_product if prepared.stock_only?
    end

    # Of a listing that is open, whether its last reading failed: which variants it has now is not known.
    def unread? = open? && @listing.last_error.present?
    # Closed or gone: the stock rule needs no pair for that.
    def open? = !@listing.nil? && !@listing.delisted? && (@listing.last_error.present? || @listing.availability != "discontinued")

    # The shop's variants without a variant of the listing behind them.
    def lost = @listing ? of_shop.where.not(prepared_variant_id: self.class.paired.select(:prepared_variant_id)).order(:id).to_a : []

    # Whether a variant of the shop stayed with an earlier listing when the
    # product followed this one (Imports::Successors::Join): code never pairs
    # it with this one, a person may.
    def left?(shop_variant) = Imports::Successors::Join.left?(shop_variant.prepared_variant.variant_key, @listing&.id)

    # Whether it would be such a one (again) once its pair with this variant of the supplier's is released.
    def left_once_released?(shop_variant, listed)
      Imports::Successors::Join.left?(Imports::Successors::Join.released(shop_variant.prepared_variant.variant_key, listed.product_id), @listing&.id)
    end

    # The variants of the listing no variant here is paired with; none where the listing is gone or its last reading failed.
    def free
      return [] if @listing.nil? || @listing.delisted? || @listing.last_error.present?

      @listing.variants.where.not(id: self.class.paired.select(:product_variant_id)).order(:position, :id).to_a
    end

    # The one variant of the listing with the options and the scale the pair
    # was made with (stock_take_ins, or the join by which the product follows
    # this listing; #170), where the listing had one such
    # variant then, has one now, and it is free; else nil. Not where a
    # person has paired the variant again or released its pair since: then
    # what was confirmed no longer says what it is.
    def certain(shop_variant)
      made = made_with[shop_variant.prepared_variant.variant_key] or return
      return unless made_with.values.count(made) == 1 && !by_person?(shop_variant)

      same = said(TakeIns.listed(@listing)).select { |_, says| says == made }.keys
      free.detect { |listed| listed.variant_key == same.first } if same.one?
    end

    private

    def of_shop = ShopVariant.where(shop_product_id: @prepared.shop_product&.id).includes(:prepared_variant)

    # The join by which the product follows the listing it reads now, or nil.
    def join = @join ||= @prepared.decisions.where(action: "join_successor").where("details->>'listing' = ?", @listing&.id.to_s).order(:id).last

    def made_with
      @made_with ||= join ? said(join.details["listed"].to_h) : begin
        ask = StockTakeIn.where(state: "taken_in").find_by(shopify_product_id: @prepared.shop_product&.shopify_product_id)
        ask && @listing && ask.card_external_id == @listing.external_id ? said(ask.shown["listing"].to_h) : {}
      end
    end

    # { variant_key => [ options, scale ] } of what TakeIns.listed gives.
    def said(listed) = Array(listed["variants"]).to_h { |key, _name, options, scale| [ key, [ options, scale.presence || listed["scale"] ] ] }

    def by_person?(shop_variant)
      confirmed = [ @prepared.decisions.where(action: "take_in_for_stock").maximum(:id), join&.id ].compact.max.to_i
      said = @prepared.decisions.where(action: "release_pair").or(@prepared.decisions.where(action: "pair_again").where.not(decided_by: Imports::Automation::BY))
      said.where("import_decisions.id > ?", confirmed).any? { |decision| decision.details["shop_variant"] == shop_variant.shopify_variant_id }
    end
  end
end
