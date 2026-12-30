module Admin
  # The words of the page "Take the stock over" (#51; docs/SHOPIFY.md,
  # "Taking over many"). What is said is worked out by
  # OlderProducts::TakeOvers and Stock::Policy: the helper decides nothing.
  module StockTakeOversHelper
    BASIS_WORDS = {
      "none_bought" => "StoreMate's export names no purchase of this variant, so 0 is proposed.",
      "no_export" => "No export of StoreMate is in use, so nothing is proposed. Enter your own units.",
      "old_export" => "StoreMate's export is more than a day old, so nothing is proposed. Upload a new one on the page “Purchases”, or enter your own units.",
      "undecided" => "A warehouse of StoreMate's export has no decision yet, so nothing is proposed. Decide on the page “Purchases”, or enter your own units.",
      "no_units" => "StoreMate knows purchases of this variant but no unit of them, so nothing is proposed. Look in StoreMate and enter your own units.",
      "not_told" => "StoreMate's export names this product, but the app cannot tell for which variant. Look in StoreMate and enter your own units."
    }.freeze

    # The same where the app reads StoreMate itself (#21).
    API_BASIS_WORDS = {
      "none_bought" => "StoreMate names no purchase of this variant, so 0 is proposed.",
      "no_export" => "StoreMate has not been read yet, so nothing is proposed. Press “Read StoreMate again” on the page “Purchases”, or enter your own units.",
      "old_export" => "What the app knows from StoreMate is more than a day old, or StoreMate does not say until when it knows your sales, so nothing is proposed. Look on the page “Purchases”, or enter your own units.",
      "undecided" => "A unit of this variant is in a warehouse nobody decided about, so nothing is proposed. Decide on the page “Purchases”, or enter your own units.",
      "no_units" => "StoreMate has fewer units of this variant than you bought, so nothing is proposed. Look in StoreMate and enter your own units.",
      "not_told" => "StoreMate names this product or its SKU in a purchase, but the app cannot tell for which variant. Look in StoreMate and enter your own units.",
      "sold_unplaced" => "Units of this product were sold in StoreMate without a variant, or on a variant the app cannot match, so nothing is proposed. Link those sales in StoreMate, or enter your own units."
    }.freeze

    # Where a line's proposed number comes from.
    def take_over_basis_text(line, export)
      return take_over_export_text(line.holding, export, line.variant) if line.basis == "export"

      (FeedSettings.storemate_api_counts? ? API_BASIS_WORDS : BASIS_WORDS).fetch(line.basis)
    end

    # What the stock rule makes of the shop's number with 0 units of the owner's own.
    def take_over_outcome_text(line)
      decision = line.outcome(0)
      return "the shop's number stays as it is: #{Stock::Policy::REASONS.fetch(decision.reason)}" if decision.leaves?
      return "#{line.available} stays: #{Stock::Policy::REASONS.fetch(decision.reason)}" unless decision.write?(line.available)

      "#{line.available} → #{decision.target}: #{Stock::Policy::REASONS.fetch(decision.reason)}"
    end

    # Who writes what follows from a take-over, and when.
    def take_over_writer_text
      mode = Imports::Automation::Mode.current
      if mode.writes.include?(:stock)
        "The scheduled run writes the stock, at most #{pluralize(FeedSettings.import_automation_stock_per_run, 'product')} an hour and #{FeedSettings.import_automation_stock_per_day} a day; " \
          "one that only goes to 0 comes first and does not count for the day."
      elsif mode.released.include?(:stock)
        "The scheduled run writes no stock now: #{mode.held == :stopped ? 'an administrator stopped it' : 'the shop it may write to is not named in the settings'}. Until then, open a product and #{writing_by_hand}."
      else
        "The scheduled run does not keep the stock (“Stock by the scheduled run” in the settings is off). Open a product and #{writing_by_hand}."
      end
    end

    # The listings behind kept stock that the daily check can read before what it knows of them is too old, or nil where it can.
    def take_over_capacity_text(kept, coming)
      days = FeedSettings.stock_supplier_max_age_hours / 24.0
      most = (FeedSettings.stock_check_batch_size * days).floor
      return if kept + coming <= most

      "The app reads #{pluralize(FeedSettings.stock_check_batch_size, 'listing')} a day for the stock it keeps. It keeps the stock behind #{kept} now, and #{coming} would be added by this list. " \
        "Above #{most}, some are read too rarely: what the supplier has is then not known, and their stock is neither lowered nor filled up. Raise “Listings a stock check” in the settings first."
    end

    private

    def writing_by_hand = "press “Check stock and prices (dry run)”, then write what it finds"
  end
end
