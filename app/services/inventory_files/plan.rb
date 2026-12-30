module InventoryFiles
  # What a file for Shopify's inventory import would say now (#51, the
  # revised plan, section (b); docs/SHOPIFY.md, "The stock file"): one row
  # per variant of a product the comparison calls "no longer listed", where
  # the number differs,
  #
  #   on hand (new) = the owner's free units + committed + unavailable
  #
  # so that what customers ordered stays covered and what can be sold
  # becomes the owner's units, or 0. From the database alone: the complete
  # reading of the shop with its comparison (handed in as the list of the
  # page "Stock sync") and what StoreMate says: the export in use, or the
  # reading of its API where a person chose that. It writes nothing.
  #
  # #blockers says why no file can be made at all, #whole_blockers why the
  # whole one cannot. A variant that cannot be in the file is named with
  # its reason (#beside), never left out silently and never set to 0
  # because its units are not known.
  class Plan
    # A line of the file, as InventoryFileRow keeps it.
    Row = Data.define(:shopify_product_id, :shopify_variant_id, :handle, :product_title, :options, :sku, :free_units, :available, :committed, :unavailable,
                      :on_hand_current, :on_hand_new) do
      def available_new = on_hand_new - committed - unavailable
    end
    # A variant that is not in the file, and why: untracked, not_stocked,
    # numbers (the shop's four numbers do not add up), cells (Csv.writable?),
    # or one of Stock::Storemate::ShopUnits::DOUBTS.
    Beside = Data.define(:variant, :reason)
    # A product the file would change: what the try with one product is chosen from.
    Product = Data.define(:id, :title, :rows) do
      def committed = rows.sum(&:committed)
    end

    attr_reader :list, :holdings

    def initialize(list:, holdings: Stock::Storemate::Holdings.current, now: Time.current)
      @list = list
      @holdings = holdings
      @now = now
    end

    def reading = @list.reading
    def upload = @holdings&.upload
    # The first line of the shop's own export: how the columns are spelled (Header).
    def header = defined?(@header) ? @header : @header = InventoryHeader.current

    # Why no file can be made, in the order a person settles it.
    def blockers
      @blockers ||= [
        (:no_reading unless reading),
        (:reading_old if reading&.old?(@now)),
        (:reading_partly if partly?),
        (:no_basis unless reading && @list.comparison.catalogue.basis?),
        (:no_upload unless upload),
        (:upload_old if upload&.old?(@now)),
        (:upload_partly if upload && @holdings.incomplete?),
        (:warehouse_undecided if upload && !@holdings.counted?),
        (:sales_not_confirmed if sales_unsure? && !looked_at?("sales")),
        (:no_header unless header),
        (:units_not_looked_at unless looked_at?("units"))
      ].compact.freeze
    end

    # Why the whole file cannot be made.
    def whole_blockers
      @whole_blockers ||= [
        *blockers, (:not_tried unless worked), (:products_not_looked_at unless looked_at?("products")), (:listings_not_looked_at unless looked_at?("listings"))
      ].compact.freeze
    end

    # The rows by product, by their titles; the products the file would change.
    def products = @products ||= changes.group_by(&:shopify_product_id).map { |id, rows| Product.new(id: id, title: rows.first.product_title, rows: rows) }
    def rows = changes
    def rows_of(product_id) = changes.select { |row| row.shopify_product_id == product_id }

    # The rows of one file: whole products, as many as Shopify's size limit
    # takes. Returns [ rows, the products left for a further file ].
    def file_rows(limit: Csv::MAX_BYTES)
      columns = header.columns
      size = columns.values.to_csv.bytesize
      taken = products.take_while { |product| (size += product.rows.sum { |row| Csv.line(row, location: reading.location_name, columns: columns).bytesize }) <= limit }
      [ taken.flat_map(&:rows), products.size - taken.size ]
    end

    def beside = worked_out.fetch(:beside)
    # Variants whose number is what the file would set it to already.
    def right = worked_out.fetch(:right)
    # Tracked variants of those products that go on selling when out of stock: no number stops them.
    def selling_on = @selling_on ||= concerned.select { |variant| variant.tracked && variant.continues? }
    def untracked = @untracked ||= beside.select { |entry| entry.reason == :untracked }.map(&:variant)
    # The others that are not in the file, { reason => variants }.
    def left_out = @left_out ||= beside.reject { |entry| entry.reason == :untracked }.group_by(&:reason).transform_values { |entries| entries.map(&:variant) }

    # The variants of the products no longer listed.
    def concerned = @concerned ||= variants.select { |variant| no_longer_listed.include?(variant.product_id) }
    def no_longer_listed = @no_longer_listed ||= (reading ? @list.comparison.ids("no_longer_listed") : []).to_set

    # --- what a person has to look at ---

    # StoreMate's purchases no product of the shop can be found for
    # (Stock::Storemate::ShopUnits::Unplaced), those with the most free units
    # first, and what could not be read last. None before the shop was read
    # completely: every purchase would look like one.
    def unplaced
      @unplaced ||= (reading && !partly? && shop_units&.unplaced || []).sort_by { |entry| [ -entry.free.to_i, entry.read? ? 0 : 1, entry.title.to_s.downcase, entry.line.to_i ] }
    end
    # Those nobody looked at yet.
    def unplaced_open
      @unplaced_open ||= InventoryConfirmation.open("units", shown("units")).to_set.then { |open| unplaced.select { |entry| open.include?(shown_unit(entry)) } }
    end
    # The file of the units sold and not linked yet has its header alone: it
    # names no time and says that nothing is open, as an old or empty one would.
    # A reading of the API says how many entries it has.
    def sales_unsure? = upload.present? && !upload.api? && upload.sales_given && upload.sales_exported_at.nil?
    def unreadable = @unreadable ||= reading ? @list.comparison.unreadable : []

    def shown(kind)
      case kind
      when "listings" then unreadable.map { |card| { "id" => card.external_id, "title" => card.title } }.sort_by { |entry| entry["id"] }
      when "units" then unplaced.map { |entry| shown_unit(entry) }
      when "sales" then sales_unsure? ? [ { "id" => "upload #{upload.id}" } ] : []
      when "products" then no_longer_listed.sort.map { |id| { "id" => id } }
      end
    end

    # What of a kind a person has looked at: each entry as it is now.
    def shown_unit(entry) = { "id" => entry.id, "title" => entry.title, "sku" => entry.sku, "units" => entry.free }
    def looked_at?(kind) = (@looked_at ||= {}).fetch(kind) { @looked_at[kind] = InventoryConfirmation.open(kind, shown(kind)).empty? }

    # The try with one product that worked, for this shop and location and today's columns.
    def worked
      return @worked if defined?(@worked)

      @worked = reading && header && InventoryFile.worked(shop_domain: reading.shop_domain, location_id: reading.location_id, location_name: reading.location_name, columns: header.columns)
    end

    private

    def variants = @list.variants
    def partly? = reading.present? && variants.size != reading.variants_count
    def changes = worked_out.fetch(:rows)

    def shop_units
      @shop_units ||= @holdings&.shop_units(variants, read_at: reading&.finished_at)
    end

    # Nothing is worked out without a reading and what StoreMate says: without the units every number would be a guess.
    def worked_out
      @worked_out ||= begin
        found = { rows: [], beside: [], right: [] }
        concerned.sort_by { |variant| [ variant.title.downcase, variant.product_id, variant.position, variant.variant_id ] }.each { |variant| place(variant, found) } if reading && upload
        found
      end
    end

    def place(variant, found)
      reason = reason_beside(variant)
      return found[:beside] << Beside.new(variant: variant, reason: reason) if reason

      row = row(variant)
      row.on_hand_new == row.on_hand_current ? found[:right] << variant : found[:rows] << row
    end

    def reason_beside(variant)
      return :untracked unless variant.tracked
      return :not_stocked unless variant.stocked
      return :numbers if variant.unavailable.negative? || variant.committed.negative?

      shop_units.of(variant.variant_id).doubt ||
        (:cells unless Csv.writable?(handle: variant.handle, title: variant.title, sku: variant.sku, options: variant.options, location: reading.location_name))
    end

    def row(variant)
      free = shop_units.of(variant.variant_id).free
      Row.new(
        shopify_product_id: variant.product_id, shopify_variant_id: variant.variant_id, handle: variant.handle, product_title: variant.title, options: variant.options, sku: variant.sku,
        free_units: free, available: variant.available, committed: variant.committed, unavailable: variant.unavailable,
        on_hand_current: variant.on_hand, on_hand_new: free + variant.committed + variant.unavailable
      )
    end
  end
end
