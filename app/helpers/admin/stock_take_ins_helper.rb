module Admin
  # The words of the page "Take in for the stock" (#51; docs/SHOPIFY.md,
  # "Taken in for the stock"). What is said here is worked out by
  # OlderProducts::TakeIns: the helper decides nothing.
  module StockTakeInsHelper
    STAGE_WORDS = {
      "to_confirm" => "Ready to take in", "to_pair" => "Choose the variants", "to_read" => "Listing not read", "asked" => "Listing asked for",
      "under_way" => "Being taken in", "taken_in" => "Taken in", "not_possible" => "Not possible here"
    }.freeze
    STAGE_MEANS = {
      "to_confirm" => "The app found the listing's variant for every variant of the shop's product. Compare them: a wrong pair later writes a wrong stock. Where one is wrong, choose the right variant.",
      "to_pair" => "The app is not sure which variant of the listing belongs to which variant of the shop. Choose for every variant, or leave its stock to the shop.",
      "to_read" => "The app knows these listings from the supplier's catalogue only. It has to read a listing's page before it can compare the variants. Products with units on offer stand first and are read first.",
      "asked" => "The hourly synchronisation reads these pages in portions.",
      "under_way" => "The app reads these products in the shop once more and links them. That takes a few minutes. There is nothing to do.",
      "taken_in" => "These are linked to their listings, and their stock is still the shop's. Next, take their stock over. " \
                    "Until then they stay in the comparison on “Shop inventory”: when the supplier no longer lists one, it is in the stock file. " \
                    "While its listing is only sold out, nothing lowers it before the take-over.",
      "not_possible" => "These cannot be taken in from here. Each says why and what you can do."
    }.freeze
    WHY_WORDS = {
      "may_be_new" => "The app cannot tell that this listing is an old one, so it would stand among the new products of the feed once its page is read. " \
                      "If that is all right, import the listing by its address on the page “Supplier catalog”. Then the product stands here again.",
      "gone" => "The supplier's page of this listing is gone. Wait for the next complete reading of the catalogue, or say under “Shop inventory” that the supplier no longer lists it.",
      "prepared" => "The app prepares this listing for the shop already. Open its page and link the product of the shop there.",
      "no_variants" => "The page of this listing names no variant, so there is nothing to compare."
    }.freeze
    PROBLEM_WORDS = {
      "may_be_new" => "Its page was not read: the app could not tell that the listing is an old one.",
      "not_read" => "Its page could not be read #{StockTakeIn::FAILURES} times in a row. Open the listing; if it is there, ask for it again.",
      "listing_gone" => "The supplier's page was gone when the app looked. Open the listing before you try again.",
      "shop_missing" => "Not taken in: the shop no longer has this product. Read the shop's inventory again.",
      "shop_changed" => "Not taken in: the product or its variants were changed in the shop since the inventory was read. Read the shop's inventory again.",
      "listing_changed" => "Not taken in: the listing's variants, their options or their scales had changed. Look at the pairs again.",
      "shop_not_asked" => "Not taken in: the shop could not be read just then. Try again.",
      "busy" => "Not taken in: the app was working on this product just then. Try again.",
      "not_possible" => "Not taken in: this product or one of its variants belongs to another product of the app already. Look under “Shop import”."
    }.freeze
    # Why a person's choices make no pairs (OlderProducts::TakeInRequests::BAD).
    BAD_CHOICES = {
      open: "choose something for every variant.", unknown: "the listing no longer has a variant you chose.",
      twice: "you chose one variant of the listing for two variants of the shop.", none: "you left every variant to the shop, so there is nothing to take in."
    }.freeze

    # Why no listing is read now (Shopify::ListingReading.held_back's code), and what happens next.
    HELD_BACK = {
      "supplier_refused" => "The supplier refused the app at the last synchronisation, so none of these pages is read now. The reading goes on by itself once a synchronisation goes through again. " \
                            "If this stays for a day, look at the page “Supplier syncs”.",
      "supplier_inactive" => "The supplier is switched off, so none of these pages is read. The reading goes on once the supplier is switched on again."
    }.freeze
    # What the stock rule does with such a product once its stock is taken over.
    AFTER_TAKE_OVER = "While the supplier delivers and you state units of your own, the shop offers exactly these. Without own units, more than #{Stock::Policy::CAP} on offer is cut to #{Stock::Policy::CAP}, " \
                      "or to what the supplier states if that is less. Once all of them are sold, the app fills them up again to the same number while the supplier delivers. " \
                      "When the supplier sells out or takes the listing down, the shop offers your own units, else 0.".freeze

    # A variant of the shop in words: its option values, or that it is the only one.
    def shop_variant_words(item) = item.option_values || "the one variant"

    # A variant of the listing in words, with the listing's own scale where the variant states none.
    def listing_variant_words(row, variant)
      [ variant.name, variant.scale.presence || row.listing.scale.presence, variant.availability&.tr("_", " ") ].compact.uniq.join(" · ")
    end

    # "about 2 to 4 hours", for a number of listings at this supplier.
    def reading_hours(count, supplier)
      least, most = Synchronization::StockListings.hours(count, supplier)
      least == most ? "about #{pluralize(least, 'hour')}" : "about #{least} to #{most} hours"
    end
  end
end
