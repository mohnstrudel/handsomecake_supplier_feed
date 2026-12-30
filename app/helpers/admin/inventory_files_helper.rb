module Admin
  # The words of the pages "Stock file" (#51; docs/SHOPIFY.md, "The stock
  # file"), for a shop owner: why a file is not made and what to do about
  # it, why a variant is not in one, and what the check after an import
  # found. What is said here is worked out by InventoryFiles; the helper
  # decides nothing.
  module InventoryFilesHelper
    KIND_WORDS = { "one_product" => "Try with one product", "whole" => "Whole file", "reverse" => "Undo file" }.freeze

    AGAIN = "Something was read or uploaded at the same moment. Nothing was made. Please try again.".freeze
    # Why a file is not made or not given out, and what to do.
    REFUSALS = {
      no_reading: "The shop's inventory has not been read yet. Open “Stock sync” and press “Read the shop's inventory”.",
      reading_old: "The shop was last read more than 24 hours ago. Open “Stock sync” and press “Read the shop's inventory”; it takes about a minute.",
      reading_partly: AGAIN, reading_replaced: AGAIN, upload_partly: AGAIN,
      no_basis: "The supplier's catalogue has not been read completely twice within the last 30 days, so the app cannot say which products are no longer listed. “Stock sync” says how far it is.",
      no_upload: "No StoreMate export is in use, so the app does not know which units are yours. Without it every number would become 0. Upload one on the page “Purchases” and press “Use this export” there.",
      upload_old: "The StoreMate export in use is more than 24 hours old: what you sold since then is missing in it. Export both files anew in StoreMate, upload them on the page “Purchases” and press “Use this export” there.",
      sales_not_confirmed: "The second StoreMate file has no entry, so it does not say when it was exported. Say below, under “No open sales”, that this is right.",
      no_header: "The app does not know yet how your shop's export spells its columns. Paste the first line of it (on this page, under “Your shop's columns”).",
      warehouse_undecided: "For one of StoreMate's warehouses nobody has said whether its units count. Say so on the page “Purchases”.",
      units_not_looked_at: "The StoreMate export has units the app cannot match with a product of the shop. Look at them first (on this page, under “Units without a product”).",
      not_tried: "First try the file with one product. The whole file is offered once the shop has been read again and that product is as the file said. A later try that did not work, or an undo of the try, asks for a new one.",
      listings_not_looked_at: "The supplier's catalogue has listings the app cannot read. Look at them first (on this page, under “Listings the app cannot read”).",
      product_not_there: "There is nothing to change for this product now, or it is not “No longer listed” any more. Choose another one.",
      nothing_to_set: "There is nothing to change: every number is as the file would set it.",
      nothing_to_put_back: "There is nothing to put back: no product has the number this file gave it. Either the file was not imported, or the numbers have changed since.",
      shown_changed: "Nothing was saved: the list has changed since the page was opened. Please look at it again.",
      file_out_of_date: "This file is out of date: a number, a title or the list of products has changed since it was made. If you have imported it already, that is as it should be. Otherwise make a new file.",
      not_reversible: "This file already puts something back. To change the stock again, make a new file.",
      reading_before: "The shop has not been read since this file was made. Open “Stock sync”, press “Read the shop's inventory”, and come back.",
      other_location: "The shop's stock location is another one than when this file was made, so the app cannot undo it.",
      products_not_looked_at: "Look through the products that are “No longer listed” first (on this page, under “The products it is about”).",
      header_empty: "Nothing was pasted. Copy the first line of the export and paste it.",
      header_lines: "Nothing was saved: that is more than one line. Paste only the first line of the export, the one with the names of the columns.",
      header_long: "Nothing was saved: that is too long for a line with the names of the columns. Paste only the first line of the export.",
      header_data: "Nothing was saved: that does not look like the line with the names of the columns. Paste the first line of the export and nothing else.",
      header_missing: "Nothing was saved: these columns are missing in the line you pasted:"
    }.freeze

    # Why a variant is not in the file, and what a person can do.
    BESIDE_WORDS = {
      warehouse_undecided: [ "A unit is in a warehouse nobody decided about", "Say on the page “Purchases” whether the units in that warehouse count as yours." ],
      units_unassigned: [ "StoreMate has units that may belong to this product", "The app cannot tell which variant a purchase belongs to. Link the purchase to the right variant in StoreMate and upload a new export, or set the number in Shopify yourself." ],
      units_missing: [ "A purchase without units in StoreMate", "StoreMate has a purchase of this variant but no units for it, so nobody can tell how many you still have. Correct it in StoreMate and upload a new export, or set the number in Shopify yourself." ],
      sales_not_known: [ "You have free units, but open sales are not known", "The second StoreMate file (units sold and not linked yet) was not uploaded with the export. Without it, a unit you have already sold could be offered again. Export both files anew in StoreMate and upload them together." ],
      sales_unassigned: [ "You have free units, and some were sold without a variant", "StoreMate has sales of this product that are not linked to one of these variants. Link them in StoreMate and upload a new export, or set the number in Shopify yourself." ],
      export_before: [ "You have free units, and the export is older than the reading of the shop", "A unit sold in between would be offered twice. Export both files anew in StoreMate now, after the shop was read, and upload them." ],
      not_stocked: [ "Not stocked at this location", "Shopify keeps no stock of this variant at your stock location, so there is no number to change." ],
      numbers: [ "Shopify's numbers do not add up", "On hand is less than available and committed together. Look at the variant in Shopify." ],
      cells: [ "Cannot be written into the file safely", "The title, the SKU or an option begins with a sign such as =, +, - or @, which a spreadsheet program would run as a formula, or the variant has more than three options. Set the number in Shopify yourself." ],
      untracked: [ "Stock not tracked", "Shopify does not count this variant's stock." ]
    }.freeze

    # The same where the app reads StoreMate itself (#21): nothing is exported or uploaded then.
    API_REFUSALS = {
      no_upload: "StoreMate has not been read yet, so the app does not know which units are yours. Without them every number would become 0. Press “Read StoreMate again” on the page “Purchases”.",
      upload_old: "What the app knows from StoreMate is more than 24 hours old, or StoreMate does not say until when it knows your sales. Press “Read StoreMate again” on the page “Purchases”; that page says what is wrong if it does not help.",
      units_not_looked_at: "StoreMate has units the app cannot match with a product of the shop. Look at them first (on this page, under “Units without a product”)."
    }.freeze
    API_BESIDE_WORDS = {
      units_unassigned: [ "StoreMate has units that may belong to this product", "The app cannot tell which variant a purchase belongs to. Link the purchase to the right variant in StoreMate; the next reading takes it in. Or set the number in Shopify yourself." ],
      units_missing: [ "Units are missing in StoreMate", "StoreMate has fewer units of this variant than you bought, so nobody can tell how many you still have. Enter them in StoreMate; the next reading takes them in. Or set the number in Shopify yourself." ],
      sales_unassigned: [ "You have free units, and some were sold without a variant", "StoreMate has sales of this product that are not linked to one of these variants. Link them in StoreMate; the next reading takes it in. Or set the number in Shopify yourself." ],
      export_before: [ "You have free units, and StoreMate's sales are older than the reading of the shop", "A unit sold in between would be offered twice. Wait until StoreMate has loaded its orders again, or press “Read StoreMate again” on the page “Purchases”." ]
    }.freeze

    # Why a row is not in an undo file.
    LEFT_WORDS = {
      kept: "the import keeps this product's stock, or knows the product, by now", gone: "the shop no longer has the variant", not_stocked: "Shopify no longer counts stock for it here",
      not_there: "the shop has another number than the file gave it: it was not imported, or the number has changed since", cells: "it cannot be written into the file safely"
    }.freeze

    OUTCOME_WORDS = {
      "as_said" => [ "as the file said", :good ], "not_changed" => [ "not changed", :warn ], "other" => [ "another number", :bad ], "gone" => [ "no longer in the shop", :bad ], nil => [ "not checked yet", :neutral ]
    }.freeze

    # What a person has to know about cancelled orders: the file leaves no unit over for them.
    CANCELLED = "If you cancel an order for one of these products later, do not let Shopify restock it, unless you have that unit yourself. A restocked unit is offered for sale again, and nobody has it.".freeze
    # Where the second file of StoreMate comes from.
    SECOND_FILE = "The second file, the units sold and not linked yet, comes from the short script for StoreMate's console in this app's documentation (docs/SHOPIFY.md, “StoreMate's export”); whoever looks after the app can run it for you.".freeze

    # The sentence of a refusal, and the heading and the advice for a reason, by the source StoreMate's units come from now.
    def inventory_refusal_text(code) = (FeedSettings.storemate_api_counts? && API_REFUSALS[code]) || REFUSALS.fetch(code)
    def inventory_beside_text(reason) = (FeedSettings.storemate_api_counts? && API_BESIDE_WORDS[reason]) || BESIDE_WORDS.fetch(reason)

    # missing: the columns a pasted line lacks (InventoryFiles::Header).
    def inventory_file_refusal(codes, missing: [])
      sentences = codes.map { |code| inventory_refusal_text(code) }.uniq.join(" ")
      missing.any? ? "#{sentences} #{missing.join(', ')}. In Shopify, choose “All states” when you export, then paste the first line of that file." : sentences
    end
    # A heading inside a sentence. A name keeps its capital letter.
    def inventory_reason(words) = words.match?(/\A(StoreMate|Shopify)\b/) ? words : words.downcase_first
    def inventory_file_kind(file) = KIND_WORDS.fetch(file.kind)
    # A name in plain letters: what the file is for and its number.
    def inventory_file_name(file) = "stock-file-#{file.id}-#{{ 'one_product' => 'one-product', 'whole' => 'whole', 'reverse' => 'undo' }.fetch(file.kind)}.csv"
    def inventory_outcome(outcome) = badge(*OUTCOME_WORDS.fetch(outcome))

    # Where a file stands, in a word or two. outcomes: { outcome => rows }.
    def inventory_file_state(file, outcomes)
      total = file.rows_count
      as_said = outcomes["as_said"].to_i
      return badge("not checked yet", :neutral) unless file.checked?
      return badge("not seen in the shop", :warn) if as_said.zero?
      return badge("#{number_with_delimiter(as_said)} of #{number_with_delimiter(total)} as it said", :warn) if as_said < total
      return badge("other products changed", :warn) if file.one_product? && file.others_changed_count.positive? && !file.others_confirmed?

      badge(file.one_product? ? "worked" : "all as it said", :good)
    end

    # A number that becomes another one, with a drawn arrow (the page's font has none).
    def inventory_change(before, after)
      tag.span(safe_join([ before, " ", icon("arrow-right", class: "inline size-3.5 align-[-0.125em]"), tag.span("to", class: "sr-only"), " ", after ]), class: "whitespace-nowrap tabular-nums")
    end

    def inventory_product_link(product_id, title)
      address = Shopify::Overview.admin_url(product_id)
      address ? external_link(title, address, class: "underline") : title
    end
  end
end
