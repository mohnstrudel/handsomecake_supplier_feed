module Admin
  # The words for the readings of StoreMate's API (#21; docs/SHOPIFY.md,
  # "StoreMate over its API"), on the page "Purchases" and wherever a number
  # of StoreMate's is shown. Those of an uploaded export are StockHelper's.
  # What is said here is worked out by Stock::Storemate; the helper decides
  # nothing.
  module StoremateHelper
    READING_STATES = {
      "kept" => [ "last good reading", :good ], "waiting" => [ "waits for you", :warn ], "passed" => [ "a newer one took its place", :neutral ],
      "left" => [ "left alone", :neutral ], "refused" => [ "not taken", :bad ]
    }.freeze

    # Why nothing is proposed for a variant, and what to do (Stock::Storemate::Holdings::DOUBTS).
    DOUBTS = {
      old: "StoreMate's units are more than a day old, or StoreMate does not say until when it knows your sales, so nothing is proposed",
      undecided: "a unit of this variant is in a warehouse nobody decided about, so nothing is proposed. Decide on the page “Purchases”",
      units_missing: "StoreMate has fewer units of this variant than you bought, so nothing is proposed. Enter the missing units in StoreMate",
      units_unassigned: "StoreMate names this product or its SKU in a purchase the app cannot give to one variant, so nothing is proposed. Link that purchase to its variant in StoreMate",
      sales_unassigned: "units of this product were sold in StoreMate without a variant, or on a variant the app cannot match, so nothing is proposed. Link those sales in StoreMate"
    }.freeze
    # The same in a list, beside the variant.
    DOUBTS_IN_SHORT = {
      old: "no proposal: too old", undecided: "no proposal: a unit is in a warehouse without a decision", units_missing: "no proposal: units are missing in StoreMate",
      units_unassigned: "no proposal: a purchase of this product or SKU has no clear variant", sales_unassigned: "no proposal: sales of this product have no clear variant"
    }.freeze

    LISTS = {
      "proposed" => "Proposed at a take-over", "kept" => "Kept by the import", "not_linked" => "Not linked yet", "no_variant" => "No variant of the shop",
      "no_units" => "Units missing", "sold_unplaced" => "Sold, variant not clear"
    }.freeze

    # Whether the button "Read StoreMate again" can do anything.
    def storemate_readable? = FeedSettings.storemate_reading? && Stock::Storemate::Client.new.missing.empty?
    def storemate_api? = FeedSettings.storemate_api_counts?
    def storemate_lists(upload) = upload.api? ? LISTS : StockHelper::STOREMATE_LISTS

    # Such a decision moves those the readings took over with it (StoremateWarehouse.decide!).
    BY_NAME_TOO = "It also holds for the warehouse of the same name in the app's own readings, until you decide about that one on a reading's page.".freeze

    # The orders StoreMate could not load, or nil: they stop nothing, and are
    # said wherever the numbers of a reading are used.
    def storemate_failed_sales_text(upload)
      return unless upload&.api? && upload.failed_sales_count.positive?

      "#{pluralize(number_with_delimiter(upload.failed_sales_count), 'order')} could not be loaded into StoreMate. A unit sold with one of them looks free here. Look at them in StoreMate."
    end

    # What a decision about a warehouse by its name changes, on the page of an upload.
    def storemate_warehouses_text
      return "What you save holds at once and for every upload. #{BY_NAME_TOO} The app takes your units from those readings now." if storemate_api?

      "What you save holds at once and for every upload: the proposals of the export in use change with it. #{BY_NAME_TOO}"
    end

    # What a reading cannot know, with its times.
    def storemate_reading_limits(reading)
      return "StoreMate does not say until when it knows your sales, so nothing is proposed from it." if reading.known_until.nil?

      known = timestamp(reading.known_until)
      reading.old? ? safe_join([ "StoreMate knew your sales until ", known, ". That is more than a day ago, so nothing is proposed." ]) : safe_join([ "Sales since ", known, " are not in it." ])
    end

    # At "Take the stock over": what StoreMate says about the variant.
    # holding: nil where no purchase names it; variant: the shop's.
    def storemate_reading_text(holding, export, variant)
      safe_join([ "StoreMate: #{storemate_reading_result(holding, export, variant)}. ", storemate_reading_limits(export.upload) ])
    end

    def storemate_reading_result(holding, export, variant)
      return export.not_told?(variant) ? DOUBTS.fetch(:units_unassigned) : "no purchase of this variant" if holding.nil?
      return DOUBTS.fetch(holding.doubt) if holding.doubt && holding.doubt != :old

      left_out = holding.left_out.values.sum
      units = "#{pluralize(holding.units, 'unit')}, #{holding.free} free (#{holding.linked} with a sale, #{left_out} left out), #{holding.unlinked_sales} sold and not linked yet"
      result = [ (holding.proposal ? "#{holding.proposal} proposed" : "nothing proposed"), ("#{holding.owed} owed" if holding.owed.positive?) ].compact.join(", ")
      "#{units}: #{result}#{'; matched by its SKU, not by the shop\'s number' if holding.by_sku}"
    end

    # --- the comparison (Stock::Storemate::Comparison) ---

    COUNT_LISTS = { "different" => "Different", "doubt" => "In doubt", "not_counted" => "Not counted", "same" => "The same" }.freeze
    # What makes StoreMate's number of a variant uncertain, and where it is put right.
    COUNT_DOUBTS = {
      "undecided" => "a unit is in a warehouse nobody decided about. Decide on the page “Purchases”",
      "units_missing" => "StoreMate has fewer units than you bought. Enter the missing ones there",
      "units_unassigned" => "a purchase of this product or SKU has no clear variant. Link it in StoreMate",
      "sales_unassigned" => "units of this product were sold without a clear variant. Link those sales in StoreMate"
    }.freeze
    COUNT_WAITS = {
      no_reading: "StoreMate has not been read yet",
      sales_unknown: "StoreMate does not say until when it knows your sales",
      kept_since: "StoreMate knew your sales only until before the app began to keep this stock. A later reading counts it",
      no_number: "the app does not know what the shop had at the time until which StoreMate knew your sales. A later reading counts it",
      not_counted_yet: "the last reading did not count it, because the shop's number was not read right before. The next one does"
    }.freeze

    # How the app comes to its number.
    def storemate_count_by_app(row)
      return "The shop's number was not read yet" if row.app.nil?

      "#{row.bought} bought, #{row.sold} sold"
    end

    # How StoreMate's number comes about: its free units less what it may not know.
    def storemate_count_by_storemate(row)
      owed = row.free.negative? ? "#{-row.free} sold that you do not have" : "#{row.free} free"
      row.sold_since.positive? ? "#{owed}, #{row.sold_since} sold in the shop that StoreMate may not know yet" : owed
    end

    # Why the number is not certain, or missing: sentences.
    def storemate_count_remarks(row)
      remarks = row.doubts.map { |doubt| COUNT_DOUBTS.fetch(doubt).upcase_first }
      remarks << "In doubt the smaller number counts: #{[ row.before, 0 ].max} before, at most #{[ row.most, 0 ].max} by StoreMate when it was counted" if row.doubts.any?
      remarks << (row.counted? ? "Not counted anew: #{COUNT_WAITS.fetch(row.waits)}" : COUNT_WAITS.fetch(row.waits).upcase_first) if row.waits
      remarks
    end

    # A number of the waiting reading beside the one in force: by how much it differs.
    def storemate_change(before, now)
      return "the same" if before == now

      apart = "#{now > before ? '+' : '−'}#{number_with_delimiter((now - before).abs)}"
      before.zero? ? apart : "#{apart} (#{now > before ? '+' : '−'}#{((now - before).abs * 100r / before).round} %)"
    end
  end
end
