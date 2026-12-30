module PlainWords
  # What a push or a dry run found in the way, and what it noted
  # (docs/SHOPIFY.md, "What a person reads"): from the stored problems of a
  # ShopPush, { "code", "detail", "blocks" }. One method per code, as in
  # PlainWords::Reasons.
  #
  # What is settled by a button or a field of the page needs no "then read the
  # shop": the dry run follows by itself (Shopify::AutoPreview). What is
  # settled in Shopify, or at the supplier's listing, does.
  class Pushes
    LABELS = {
      # In the way, on this page.
      "on_hold" => "Paused or excluded", "not_ready" => "Not ready yet", "review_open" => "Something is still open", "stock_only" => "Taken in for its stock only", "preparation_due" => "Has to be prepared again", "no_variant" => "No variant to sell",
      "sku_missing" => "SKU missing", "price_missing" => "Price missing", "cost_missing" => "Cost missing", "option_value_missing" => "Edition, colour or scale missing",
      "variants_indistinct" => "Variants look the same", "stock_undecided" => "Starting stock not known", "title_missing" => "Title missing", "description_changed_in_shop" => "Description changed in the shop",
      "lines_no_longer_released" => "Lines no longer released",
      "description_missing" => "Description missing", "no_image" => "No image approved", "studio_missing" => "Studio missing",
      # In the way, in the shop.
      "references_missing" => "The shop's entries are not known", "references_outdated" => "The shop's entries are too old",
      "shop_not_read" => "The shop could not be read", "skus_not_read" => "The shop could not be read",
      "sku_in_shop" => "SKU already in the shop", "title_in_shop" => "Title already in the shop", "similar_in_shop" => "Maybe in the shop already",
      "sku_of_other_statue" => "SKU of another statue", "title_of_other_statue" => "Title of another statue", "product_category_missing" => "Shopify's category not found",
      "scale_not_in_shop" => "Scale not in the shop", "edition_not_in_shop" => "Edition not in the shop", "color_not_in_shop" => "Colour not in the shop",
      "franchise_not_in_shop" => "Franchise not in the shop", "warehouse_location_not_in_shop" => "Warehouse location not in the shop",
      "no_sales_channel" => "No sales channel", "stock_location_unclear" => "Location of the stock not clear", "shop_product_missing" => "No longer in the shop",
      "studio_in_shop" => "Studio not created",
      "scopes_missing" => "The app lacks a permission", "preview_outdated" => "Something changed since the dry run",
      # In the way of an activation.
      "nothing_to_activate" => "Not in the shop yet", "nothing_to_maintain" => "Not in the shop yet", "not_created_by_import" => "Not created by the app",
      "not_a_draft" => "Not a draft", "draft_incomplete" => "The draft lacks something", "draft_differs" => "The draft is different", "images_not_ready" => "Images not ready",
      # Of "Push & activate".
      "chain_outdated" => "Something changed meanwhile", "chain_out_of_time" => "It took too long", "product_busy" => "Somebody else was working on it",
      "push_not_released" => "Pushes are switched off", "push_not_confirmed" => "Nobody confirmed this push",
      # Notes.
      "starting_stock_zero" => "Starts with stock 0", "other_statue_in_shop" => "Another statue in the shop", "similar_beside_link" => "Another product looks like this one",
      "product_type_open" => "No product type", "metafield_undefined" => "A field the shop does not have", "metafield_type" => "A field of another kind",
      "metafield_choice" => "A value the shop does not offer", "studio_to_create" => "New studio", "studio_alike" => "Studio maybe in the shop already", "warehouse_location_open" => "No warehouse location",
      "translation_missing" => "Translation missing", "selling_plan_group_missing" => "No instalment plan", "selling_plan_through_seal" => "Instalment plan through Seal",
      "selling_plan_by_hand" => "Instalment plan by hand", "variant_not_in_shop" => "Variant not in the shop", "own_sku_replaced" => "SKU replaced",
      "assumption_not_added" => "An assumed value is not added",
      "version_lines_in_shop" => "The shop explains the letters already", "version_lines_not_added" => "Lines of the letters not added",
      "version_lines_removed" => "Lines of the letters not in the shop",
      "version_lines_release_outdated" => "Released lines no longer fit", "version_lines_not_confirmed" => "Lines of the letters left out",
      "description_rewritten" => "Description saved in another form", "image_failed" => "The shop could not use an image", "images_processing" => "Images still in work",
      "still_missing" => "Still missing in the shop", "differs_after_write" => "Different in the shop",
      "warehouse_location_changed_meanwhile" => "Warehouse location changed meanwhile", "warehouse_location_not_shown" => "Warehouse location not seen in the shop", "stock_not_recorded" => "Stock not kept by the app",
      "already_active" => "Active already", "channels_pending" => "Not visible everywhere yet",
      "plan_blocked" => "Only a part can be written", "values_left" => "Prices and discounts left alone", "stock_left" => "Stock left alone",
      "prices_wait" => "Prices wait", "cost_kept" => "Cost kept", "place_kept" => "Warehouse location kept", "stock_not_taken_over" => "Stock not taken over",
      "stock_location_changed" => "The stock's location changed", "stock_item_missing" => "Variant unknown in the shop", "stock_not_at_location" => "No stock at the location",
      "refill_waits" => "Refill waits", "successor_proposed" => "Stock waits for your decision", "supplier_unknown" => "The supplier's stock is not known",
      "price_kept" => "Price kept", "discount_variant_missing" => "Discount for a missing variant", "compare_at_in_shop" => "A discount made by hand",
      "discount_not_below_price" => "Discount too large", "discount_changed_in_shop" => "Discount changed in the shop", "discount_unanswered" => "Discount without an answer",
      "still_in_instalment_plan" => "Still in the instalment plan", "stock_changed_meanwhile" => "Stock changed meanwhile"
    }.freeze

    RELEASE_ANEW = "If you want them there, take the release back under \"What the letters stand for\" and release them again.".freeze
    SAME_STUDIO = "If it is the same studio, write it in the field \"Studio / manufacturer\" as the shop does, and save. If it is another one, push the product yourself: that creates the studio.".freeze
    KINDS = { "scale" => "scale", "edition" => "edition", "color" => "colour" }.freeze
    # What the shop has or lacks, by the names Shopify::Completion gives them.
    FIELDS = {
      "product.descriptionHtml" => "the description", "product.vendor" => "the studio", "product.productType" => "the product type", "product.title" => "the title",
      "product.template" => "the page layout", "product.tags" => "the tags", "product.category" => "the category", "variant.sku" => "a SKU", "variant.cost" => "a cost",
      "variant.price" => "a price", "variant.stock" => "the starting stock", "media" => "the images", "publication" => "a sales channel", "variant_not_in_shop" => "a variant", "image_failed" => "an image", "images_processing" => "an image",
      "price, compare-at price or cost" => "the price, the crossed-out price or the cost",
      "version_lines" => "the lines of the letters", "selling_plan" => "the instalment plan", "status" => "the status"
    }.freeze
    TRANSLATED = { "title" => "title", "body_html" => "description", "option" => "names of the options" }.freeze

    # The findings of a push's problems: problems of one code together, in
    # their order. push: the ShopPush, whose kind says which button reads again.
    def self.call(problems, push: nil, prepared: push&.prepared_product)
      pushes = new(prepared, push)
      problems.group_by { |problem| problem["code"].to_s }.map { |code, own| pushes.finding(code, own) }
    end

    def self.label(code) = LABELS.fetch(code.to_s) { code.to_s.humanize }

    # Codes in words, for a sentence that lists them.
    def self.labels(codes) = codes.map { |code| Reasons::LABELS.key?(code) && !LABELS.key?(code) ? Reasons.label(code) : label(code) }.uniq

    # A field of the shop's product in words, by its stored name.
    def self.field(name)
      name = name.to_s.strip
      if (found = name.match(/\Atranslation\.([a-z-]+)\.(\w+)/i))
        return "the #{PreparedVersionLine::LANGUAGES.fetch(found[1].downcase, found[1])} #{TRANSLATED.fetch(found[2], 'text')}"
      end
      return "the field \"#{name.delete_prefix('metafield.').tr('_', ' ')}\"" if name.start_with?("metafield.")

      FIELDS.fetch(name) { name.tr("_", " ") }
    end

    def initialize(prepared, push) = @c = Context.new(prepared: prepared, push: push)

    def finding(code, problems)
      details = problems.map { |problem| problem["detail"].to_s.strip }
      sentences = LABELS.key?(code) ? Array(public_send(code, details)) : [ say("#{self.class.label(code)}.") ]
      Finding.new(code: code, label: self.class.label(code), sentences: sentences, entries: problems)
    end

    # --- in the way, on this page

    def on_hold(details)
      case details.first
      when /joined/ then say("This listing now belongs to another product of the shop.", "Go on with that product.")
      when /stock alone/ then say("This product was taken in for its stock only, so nothing else of it is written.", "There is nothing to do.")
      when /excluded/ then say("A person excluded this product.", "To import it after all, press \"Release\".")
      else say("A person paused this product.", "Press \"Release\".")
      end
    end

    def stock_only(_) = say("This product was taken in for its stock only, so nothing else of it is written.", "There is nothing to do.")

    # From the product as it is now: the dry run may be older than what holds it.
    def not_ready(_) = @c.not_ready.then { |now| now.todo ? now : say(now.says, "Press #{@c.again}") }
    # Active in the shop and in review (#182): only the stock goes on.
    def review_open(_) = say("Something about this product is still open, so no price of it is written and only its stock is kept.", @c.not_ready.todo || "Press #{@c.again}")
    def preparation_due(_) = say("Something about the listing or the product changed, so it has to be prepared again first.", "#{@c.prepare.upcase_first}.")
    def no_variant(_) = say("No variant of this product can be sold.", "Press #{FETCH} to see whether the supplier has one again. When it is done, #{@c.prepare}.")
    def sku_missing(details) = say("#{variants(details)} no SKU.", "Enter it under #{VARIANTS}.")
    def price_missing(details) = say("#{variants(details)} no price.", "Enter it under #{VARIANTS}.")

    def cost_missing(details)
      details.partition { |detail| detail.include?("shipping cost") }.zip([ true, false ]).filter_map do |own, shipping|
        next if own.empty?

        names = named(own).then { |found| found.any? ? PlainWords.quoted(found) : "a variant" }
        one = own.one?
        if shipping then say("The shipping cost of #{names} is missing, so the app does not know what #{one ? 'it costs' : 'they cost'} you.", "Enter \"Shipping EUR\" under #{VARIANTS}.")
        else say("The app does not know what #{names} #{one ? 'costs' : 'cost'} you, because the supplier's price is missing.", "Press #{FETCH}. When it is done, #{@c.prepare}.")
        end
      end
    end

    def option_value_missing(details)
      details.group_by { |detail| detail[/no value for the option (\w+),/, 1] }.map do |option, own|
        next say("A variant lacks its edition, colour or scale, but other variants have one.", "Choose it under #{VARIANTS}.") if option.nil?

        say("#{variants(own)} no #{option == 'Color' ? 'colour' : option.downcase}, but other variants have one.", "Choose it under #{VARIANTS}.")
      end
    end

    def variants_indistinct(_) = say("Some variants look the same: they have the same edition, scale and colour.", "Give each its own edition, scale or colour under #{VARIANTS}.")

    def stock_undecided(details)
      names = named(details)
      if details.any? { |detail| detail.match?(/listing is (?:closed|gone)/) }
        return say("The supplier no longer sells #{names.any? ? PlainWords.quoted(names) : 'this product'}, so the app cannot create #{names.any? ? 'this product' : 'it'}.",
                   "If you do not want it any more, press \"Exclude from the import\" under \"More\".")
      end
      todo = if details.any? { |detail| detail.match?(/refused/) } then "The supplier's page refused the last request. Wait for the next successful synchronisation, then press #{FETCH}."
      elsif details.any? { |detail| detail.include?("switched off") } then "The supplier is switched off, so the app does not read it."
      else @c.then_again("Press #{FETCH} and wait until it is done")
      end
      say("The app does not know whether the supplier still has #{names.any? ? PlainWords.quoted(names) : 'the variants'}, so it cannot set a starting stock.", todo)
    end

    def title_missing(_) = say("This product has no title.", "Enter it in the field \"Title\" and save.")
    def description_missing(_) = say("This product has no description.", "Write it under \"Descriptions\" and save.")
    def no_image(_) = say("No image of this product is approved.", @c.approve_an_image)
    def studio_missing(_) = say("This product has no studio.", "Enter it in the field \"Studio / manufacturer\" and save.")

    # --- in the way, in the shop

    def references_missing(_) = say("The app does not know the shop's editions, franchises and other entries yet.", "Press #{READ_ENTRIES} under #{VARIANTS}.")
    def references_outdated(_) = say("What the app knows of the shop's editions, franchises and other entries is too old.", "Press #{READ_ENTRIES} under #{VARIANTS}.")
    def shop_not_read(details)
      soon = details.any? { |detail| detail.include?("within the last hour") } ? "an hour at most" : "a few minutes"
      say("The app could not read all products of the shop, so it cannot tell whether the shop has this one already.", "Wait #{soon}, then press #{@c.again}")
    end

    def skus_not_read(_) = say("The app could not find out whether the shop uses these SKUs already.", "Wait a few minutes, then press #{@c.again}")

    def sku_in_shop(details)
      details.map do |detail|
        found = detail.match(/\AThe shop already has the SKU (?<sku>.+?): "(?<title>.*)" \(/m)
        decide(found ? "The shop already has the SKU #{found[:sku]}: \"#{found[:title]}\"." : "The shop already has a product with this SKU.")
      end
    end

    def title_in_shop(_) = decide("The shop already has a product with this title.")

    def similar_in_shop(details)
      titles = found_titles(details)
      decide(titles.any? ? "The shop already has #{titles.one? ? 'a product that looks' : 'products that look'} like this one: #{PlainWords.quoted(titles)}." : "The shop already has a product that looks like this one.")
    end

    def sku_of_other_statue(details) = say("#{other(details)} has the SKU this product would get. Two products cannot share one.", own_value("SKU", "under #{VARIANTS}", locked: locked_sku?(details)))
    def title_of_other_statue(details) = say("#{other(details)} has the title this product would get.", own_value("title", "in the field \"Title\"", locked: @c.prepared&.locked?("title")))

    def product_category_missing(details)
      category = details.first[/the full name "(.+?)"/, 1]
      say("A new product needs Shopify's category#{" \"#{category}\"" if category}, and the app did not find exactly one with this name.",
          "Press #{READ_ENTRIES} under #{VARIANTS}. If it stays like this, the app itself has to be changed.")
    end

    def scale_not_in_shop(details) = entry("scale", details)
    def edition_not_in_shop(details) = entry("edition", details)
    def color_not_in_shop(details) = entry("colour", details)

    def franchise_not_in_shop(details)
      name = details.first[/\A"(.+)" is not a franchise entry/, 1]
      say("The shop has no franchise #{name ? "\"#{name}\"" : 'of this name'}.",
          "Create it on the page \"Franchises\", or in Shopify with exactly this name. After that, press #{READ_ENTRIES}.")
    end

    def warehouse_location_not_in_shop(details)
      name = details.first[/entry for "(.+?)"/, 1]
      say("The shop has no warehouse location #{name ? "\"#{name}\"" : 'of this name'}.", "Create it in Shopify with exactly this name, then press #{READ_ENTRIES}.")
    end

    def no_sales_channel(_) = say("The app knows no sales channel of the shop.", "Press #{READ_ENTRIES} under #{VARIANTS}.")

    def stock_location_unclear(details)
      count = details.first[/The shop has (\d+) locations/, 1]
      say("The app cannot tell where the stock belongs#{": the shop has #{count} locations" if count}. It needs exactly one active location of your own.",
          "Check the locations in Shopify (Settings, Locations), then press #{READ_ENTRIES} under #{VARIANTS}.")
    end

    def shop_product_missing(_)
      link = @c.prepared&.shop_product
      todo = if link&.existing? then "If it was deleted on purpose, press \"Remove link\"."
      else "If it was deleted on purpose, press \"Exclude from the import\" under \"More\"."
      end
      say("This product is no longer in the shop. The app does not create it a second time.", todo)
    end

    def scopes_missing(details)
      scopes = details.first[/has not granted the app (.+?): release/, 1]
      say("The shop does not allow the app to do everything this needs#{" (missing: \"#{scopes}\")" if scopes}.", @c.then_again("Approve the app's new version in Shopify"))
    end

    def studio_in_shop(details)
      names = details.filter_map { |detail| detail[/\AThe shop has (.+), read right before/m, 1] }
      return say("The scheduled run created no studio, because it could not read all studios of the shop first. Nothing was sent.", push_it) if names.empty?

      say("The scheduled run created no studio, because it found #{names.first} in the shop first. Nothing was sent.", SAME_STUDIO)
    end

    def preview_outdated(_) = say("Something changed after the dry run, so nothing was written.", @c.again_and_write)

    # --- in the way of an activation

    def nothing_to_activate(_) = say("The shop does not have this product yet.", push_it)
    def nothing_to_maintain(_) = say("The shop does not have this product yet, so there is no stock to keep.", push_it)
    def not_created_by_import(_) = say("The shop had this product before the app. The app does not change whether customers see it.", "Change its status in Shopify.")

    def not_a_draft(details)
      status = details.first[/shop's product is (\w+), not a draft/, 1]
      say("In the shop this product is #{status ? "\"#{status}\"" : 'not a draft'}, and the app only activates drafts.", "If you want to activate it from here, set it to \"Draft\" in Shopify, then press #{@c.again}")
    end

    def draft_incomplete(details)
      by_hand, details = details.partition { |detail| detail.include?("and no push can add them now") }
      return [ lines_by_hand, *(draft_incomplete(details) if details.any?) ] if by_hand.any?

      lacking = details.first[/still lacks (.+?): push it first/, 1].to_s.split(", ").map { |name| self.class.field(name) }.uniq
      say("The draft in the shop still lacks #{lacking.any? ? lacking.to_sentence : 'something'}.", push_it)
    end

    def draft_differs(details)
      fields = details.first.scan(/(?:in|\),) ([a-z]\S*)(?: \([^()]*\))? \(the shop: /).flatten.map { |name| self.class.field(name) }.uniq
      say("The draft in the shop is not the same as this page#{". Different: #{fields.to_sentence}" if fields.any?}.", @c.then_again("Change it here or in Shopify"))
    end

    def images_not_ready(details)
      return say("The shop could not use an image of the draft.", @c.then_again("Remove or replace the image in Shopify")) if details.first.include?("image_failed")

      say("The shop is still working on the images of the draft.", "Wait a minute, then press #{@c.again}")
    end

    # --- "Push & activate"

    def chain_outdated(_) = say("Something changed after the click, so \"Push & activate\" stopped.", click_again)
    def chain_out_of_time(_) = say("\"Push & activate\" took too long and stopped.", click_again)

    # Of any push, dry runs included: only the sentence of "Push & activate" names it.
    def product_busy(details)
      return say("Something else was working on this product, so \"Push & activate\" stopped.", click_again) if details.first.include?("Push & activate")
      return say("Something else was working on this product, so nothing was read.", "Wait a minute, then press #{@c.again}") if details.first.include?("Nothing was read")

      say("Something else was working on this product, so nothing was sent.", "Wait a minute. #{@c.again_and_write}")
    end

    def push_not_confirmed(details)
      why = case details.first
      when /is not an administrator/ then "The person who confirmed this is no longer an administrator"
      when /the shop configured now|does not name the configured shop/ then "The app is connected to another shop now"
      else "Something changed after this was confirmed"
      end
      # "Push & activate" may have sent its first part before.
      said = "#{why}, so #{details.first.include?('Nothing was sent') ? 'nothing was sent' : 'the app stopped there'}."
      return say(said, "An owner names the shop of the scheduled run under \"Settings\".") if details.first.start_with?("IMPORT_AUTOMATION_SHOP")

      say(said, @c.again_and_write)
    end

    def push_not_released(_) = say("Pushes from this page are switched off.", "An owner switches them on under \"Settings\".")

    # --- notes of a push

    def starting_stock_zero(details) = named(details).then { |names| say("#{names.any? ? PlainWords.quoted(names) : 'A variant'} #{names.size > 1 ? 'start' : 'starts'} with stock 0, because the supplier is sold out.") }

    def other_statue_in_shop(details)
      titles = details.filter_map { |detail| detail[/\AThe shop has "(.*?)" \(/m, 1] }
      say("The shop has #{titles.any? ? PlainWords.quoted(titles) : 'a similar product'}. You said that is another statue.")
    end

    def similar_beside_link(details)
      titles = found_titles(details)
      say("The shop has another product that looks like this one#{": #{PlainWords.quoted(titles)}" if titles.any?}.", "Say whether it is another statue: \"What the shop has\", button \"Another statue\".")
    end

    def product_type_open(_) = say("The app found no fitting product type, so it stays empty in the shop.")
    def metafield_undefined(details) = left_out(details, "The shop does not have the field")
    def metafield_type(details) = left_out(details, "In the shop this field is of another kind")

    def metafield_choice(details)
      details.map do |detail|
        found = detail.match(/\A"(?<value>.+)" is not among the choices of (?<field>\S+):/m)
        say(found ? "The shop does not offer \"#{found[:value]}\" for the field \"#{field_name(found[:field])}\", so it is left out." : "The shop does not offer a value of this product, so it is left out.")
      end
    end

    def studio_to_create(details)
      name = details.first[/\A"(.+)" is not among/m, 1]
      say("The shop does not have the studio#{" \"#{name}\"" if name} yet. It is created together with the product.")
    end

    # The name of the studio stands before the words of the stored text: a name may have quotation marks of its own.
    def studio_alike(details)
      names = details.filter_map { |detail| detail[/\AThe shop has the studio "(.+?)", which may be "/m, 1] }.uniq
      return say("The shop may have this studio already, written a little differently.", SAME_STUDIO) if names.empty?

      say("The shop has #{names.one? ? 'the studio' : 'the studios'} #{PlainWords.quoted(names)}. #{names.one? ? 'That' : 'One of them'} may be the studio of this product, written a little differently.", SAME_STUDIO)
    end

    def warehouse_location_open(_) = say("The app does not know where the goods are (in production, or in a warehouse), so it leaves this empty.")

    def translation_missing(details)
      languages = details.filter_map { |detail| detail[/The shop publishes "(.+?)"/, 1] }.map { |code| PreparedVersionLine::LANGUAGES.fetch(code, code) }
      say("There is no #{languages.any? ? languages.to_sentence(two_words_connector: ' or ', last_word_connector: ' or ') : 'translated'} text. Customers read the English one.")
    end

    def selling_plan_group_missing(details)
      name = details.first[/group "(.+?)"/, 1]
      say("The shop has no instalment plan#{" \"#{name}\"" if name}, so the product gets none.")
    end

    def selling_plan_through_seal(_) = say("The app adds the product to the instalment plan in Seal.")

    def selling_plan_by_hand(details)
      name = details.first[/\A"(.+?)" belongs to/, 1]
      say("The app cannot add the product to the instalment plan#{" \"#{name}\"" if name}.", "Add it by hand in the app that runs the instalment plan.")
    end

    def variant_not_in_shop(details) = named(details).then { |names| say("The shop's product lacks #{names.any? ? "the variant #{PlainWords.quoted(names)}" : 'a variant'}. The app does not add variants to it.") }

    def own_sku_replaced(details)
      details.map do |detail|
        found = detail.match(/\AThe SKU (\S+) was written by the import .+: (\S+) takes its place/)
        say(found ? "The SKU #{found[1]} becomes #{found[2]}." : "A SKU the app wrote is replaced by a new one.")
      end
    end

    def assumption_not_added(details)
      details.map { |detail| say("#{detail[/\A(The .+?) is an assumption/, 1] || 'A value'} is only assumed, so it is not added to the shop's product.") }
    end

    # The lines of the letters in a description the shop has (#117; Shopify::ReleasedLines).
    def version_lines_in_shop(_) = say("The shop's description says something about the versions already. The app leaves it as it is.", "If it does not say what each letter stands for, change it in Shopify.")

    def version_lines_not_added(details)
      details.map do |detail|
        why = detail[/are not added: (.+)\z/m, 1]
        case detail
        when /cannot be added to the (\w+) description: .+ with these lines: (.+)\z/m
          say("The #{Regexp.last_match(1)} description in the shop belongs to an earlier English one, so the lines of the letters are not added to it.", "Bring it up to date in Shopify, with these lines: #{Regexp.last_match(2).delete_suffix('.')}.")
        when /no word of it can be read/ then say("The lines of the letters are not added, because the shop's description has only empty code and no words.", "Write a description in Shopify. Or empty it there completely, its HTML too: the next push then adds the one of this page.")
        when /text is outdated already/ then say("The lines of the letters are not added, because the #{detail[/shop's (\w+) text/, 1]} description in the shop belongs to an earlier English one.", "Bring it up to date in Shopify. #{@c.again_and_write}")
        when /description in "(.+?)" too/ then say("The lines of the letters are not added, because the shop also has this description in \"#{Regexp.last_match(1)}\", and the app has no lines in that language.", "Write the lines in Shopify yourself, in every language.")
        when /sent the lines to the shop's (\w+) text before/ then say("The app added the lines to the #{Regexp.last_match(1)} description before, and they are not there now, so nothing is added.", RELEASE_ANEW)
        when /lists versions or names a letter already/ then say("The lines of the letters are not added, because the shop's #{detail[/shop's (\w+) text/, 1]} description names a letter already and the English one does not.", "Write the lines in Shopify yourself, in every language.")
        else say("The lines of the letters are not added#{": #{why.delete_suffix('.')}" if why}.", "Write them in Shopify yourself, in every language.")
        end
      end
    end

    def version_lines_removed(details)
      details.map do |detail|
        name = detail[/the shop's (.+? descriptions?) do(?:es)? not have them/, 1] || "description"
        say("The app sent the lines of the letters once, but the shop's #{name} #{name.end_with?('s') ? 'do' : 'does'} not have them now. The app does not add them a second time.", RELEASE_ANEW)
      end
    end

    def lines_no_longer_released(_) = say("The lines of the letters are no longer released, so nothing was written.", "Look at them under \"What the letters stand for\" and release them again. #{@c.again_and_write}")
    def version_lines_release_outdated(details)
      return say("This product was linked to another product of the shop after the lines of the letters were released, so none is added.", "Look at them under \"What the letters stand for\" and release them again.") if details.any? { |detail| detail.include?("linked to another product") }

      say("The lines of the letters changed after they were released, or they cannot be sent now, so none is added.", "Look at them under \"What the letters stand for\" and release them again.")
    end

    def version_lines_not_confirmed(_) = say("The lines of the letters are left out: only a push from this page adds them.")
    def description_changed_in_shop(_) = say("Somebody changed the description in the shop after the dry run, so nothing was written.", @c.again_and_write)
    def description_rewritten(_) = say("The shop changed the form of the description when it saved it. Its words are the same.")

    def image_failed(details)
      found = details.first.match(/could not process (\d+) of the product's (\d+) images/)
      say(found ? "The shop could not use #{found[1]} of #{found[2]} images." : "The shop could not use an image.", "Look at the images in Shopify, and remove or replace what is broken.")
    end

    def images_processing(_) = say("The shop is still working on the images.", "Wait a minute, then press #{@c.again}")

    def still_missing(details)
      return say("The shop does not show this product as active.", "Look at it in Shopify.") if details.any? { |detail| detail.start_with?("status:") }

      fields = details.filter_map { |detail| detail[/\A(.+?): /, 1]&.then { |name| self.class.field(name) } }.uniq
      say("After the push the shop still lacks #{fields.to_sentence.presence || 'something'}.", push_it)
    end

    def differs_after_write(details)
      stock, other = details.partition { |detail| detail.match?(/\A(?:variant\.)?stock \(/) }
      fields = other.map { |detail| self.class.field(detail[/\A(.+?)(?: \(.+?\))?(?:: | is not )/, 1] || "a value") }.uniq
      [
        (say("The shop's stock of #{stock.filter_map { |detail| detail[/stock \((.*?)\)/, 1] }.uniq.to_sentence} is not the number the app wrote.", PlainWords.write_stock) if stock.any?),
        (say("The shop shows something else than this page for: #{fields.to_sentence}.", "Change it here or in Shopify.") if fields.any?)
      ].compact
    end

    def warehouse_location_not_shown(_)
      say("The app set the warehouse location, and the shop does not show it. The stock is not affected.", "Look at the warehouse location of the product in Shopify.")
    end

    def warehouse_location_changed_meanwhile(_)
      say("Somebody changed the warehouse location in the shop while the app was working, so the app did not write over it.", PlainWords.write_stock)
    end

    # A variant is known again by the SKU the creating push sent (Stock::Mapping), which need not be the one of the page any more.
    def stock_not_recorded(_)
      link = @c.prepared&.shop_product
      sent = link ? Stock::Mapping.creation_of(@c.prepared, link)&.variants.to_a.filter_map { |entry| entry["sku"].presence } : []
      say("The app cannot tell some variants of the shop's product apart, so it does not keep their stock.",
          "Give each variant in Shopify the SKU the app gave it#{" (#{PlainWords.quoted(sent)})" if sent.any?}, then press #{READ_STOCK}")
    end

    def already_active(_) = say("Customers can see this product already.")

    def channels_pending(details)
      names = details.first[/as published yet: (.+)\.\z/, 1]
      say("The product is active. #{names ? "It is not visible yet in: #{names}." : 'Some sales channels do not show it yet.'}")
    end

    # --- notes of keeping the stock

    def plan_blocked(_)
      say("Something is in the way of this product, so nothing is refilled. The app still lowers the stock where it has to.", settle_first)
    end
    def values_left(_) = say("This run looks after the stock, and sets \"In Production\" to \"Released in China\" once the goods are in stock. Price, cost and discounts stay as they are.")
    def stock_left(_) = say("This run looks after the prices: your discounts, a price that rose, the cost and a warehouse location you set. The stock has a run of its own.")
    def prices_wait(details)
      return say("The stock could not be kept as planned in this run, so it only ended the discounts that are over. The other prices wait for the next run.") if details == [ Shopify::Maintenance::ENDS_ALONE_DETAIL ]

      say("Something is in the way of this product, so no price is raised and no discount starts. A discount that is over still ends.", settle_first)
    end
    def cost_kept(details) = say("The cost of #{skus(details)} in the shop is not the one the app wrote last, so the scheduled run leaves it.", "To write the one from here, do it yourself. #{PlainWords.write_stock}")
    def place_kept(_) = say("The warehouse location in the shop is not the one the app wrote last, so the scheduled run leaves it.", "To write the one from here, do it yourself. #{PlainWords.write_stock}")
    # The form is there once the app knows which variant of the shop is which.
    def stock_not_taken_over(_)
      ready = @c.prepared&.shop_product&.shop_variants&.any?
      say("The shop had this product before the app, so the app does not touch its stock.", ("To let the app keep it, use \"Take the stock over\"." if ready))
    end

    def stock_location_changed(details) = say("The app keeps the stock of #{skus(details)} at another location than the shop's one now, so it writes nothing.", "Check the locations in Shopify (Settings, Locations).")
    def stock_item_missing(details) = say("The shop no longer knows the variant #{skus(details)}, so its stock is not written.", "Look at the product's variants in Shopify.")
    def stock_not_at_location(details) = say("The shop keeps no stock of #{skus(details)} at its location, so nothing is written.", "Switch the location on for this variant in Shopify.")

    def refill_waits(details)
      return say("#{skus(details)} should be refilled, but something is in the way of this product.", settle_first) if details.all? { |detail| detail.include?("something blocks the plan") }

      say("#{skus(details)} should be refilled, but the supplier's listing could not be read now.", "Press #{FETCH}. When it is done, come back. #{PlainWords.write_stock}")
    end

    def successor_proposed(details) = say("The stock of #{skus(details)} stays as it is, because the supplier may have listed this statue again.", "Decide that under \"A successor listing\".")

    def supplier_unknown(details)
      say("The app does not know whether the supplier still has #{skus(details)}, so the stock stays as it is.", "Press #{FETCH}. When it is done, come back. #{PlainWords.write_stock}")
    end

    def price_kept(details) = say("The price of #{skus(details)} is higher in the shop than here. A price never goes down by itself, so it stays.")
    def discount_variant_missing(details) = say("The shop no longer has the variant #{skus(details)}, so its discount is not written.", "End the discount under \"Discounts\".")
    def compare_at_in_shop(details) = say("#{skus(details)} already has a crossed-out price in the shop, so your discount does not start.", "Remove the crossed-out price in Shopify. #{PlainWords.write_stock}")
    def discount_not_below_price(details) = say("The discount of #{skus(details)} is not smaller than its price, so it is not written.", "Enter a smaller amount under \"Discounts\".")

    def discount_unanswered(details) = say("The shop did not answer when the app wrote the discount of #{skus(details)}. It may still arrive, so nothing of its price is written now.", "Wait a minute. #{PlainWords.write_stock}")

    def discount_changed_in_shop(details)
      return discount_lost(details) if details.first.include?("got no answer")

      found = details.first.match(/wrote the price (?<price>\S+) and the compare-at price (?<regular>\S+),/)
      todo = found && details.one? ? "Set them in Shopify to #{found[:price]} and #{found[:regular]} (crossed out) again." : "Set them in Shopify as the app wrote them."
      say("Somebody changed the price or the crossed-out price of #{skus(details)} in the shop. The app does not overwrite that.", "#{todo} #{PlainWords.write_stock}")
    end

    # Made by the runs before 2026-12-30: goods in stock stay in the plan now (owner, #22).
    def still_in_instalment_plan(details)
      names = details.first[/still in (.+?): a person/, 1]
      say("The goods are in stock now, and the product is still in the instalment plan#{" #{names}" if names}.", "If it should not be there any more, take it out in Seal.")
    end

    def stock_changed_meanwhile(details) = say("The shop's stock of #{skus(details)} changed while the app was working (maybe a sale), so nothing was written.", PlainWords.write_stock)

    private

    def discount_lost(details)
      sent = details.first.match(/sent the price (?<price>\S+) and (?:the compare-at price (?<regular>[\d.]+)|no compare-at price), got no answer/)
      say("The shop did not answer when the app wrote the discount of #{skus(details)}, and now it has other prices. The app does not overwrite them.",
          "#{sent && details.one? ? lost_prices(sent, details.first) : "Set them in Shopify as the app sent them."} #{PlainWords.write_stock}")
    end

    # Of a start also the price from before: a person may not want the discount any more.
    def lost_prices(sent, detail)
      return "Set the price in Shopify to #{sent[:price]} and take the crossed-out one out." unless sent[:regular]

      before = detail[/what it had before \(([\d.]+) and no compare-at price\)/, 1]
      "Set them in Shopify to #{sent[:price]} and #{sent[:regular]} (crossed out)#{", or, without the discount, to #{before} and no crossed-out price" if before}."
    end

    def lines_by_hand = say("The draft in the shop lacks the lines of the letters you released, and a push cannot add them now.", "The other sentence about the lines says why. Do that, or take the release back under \"What the letters stand for\".")

    # A sentence that ends in the name of a button gets its full stop here.
    def say(says, todo = nil) = Sentence.new(says: says, todo: todo&.then { |text| text.end_with?(".") ? text : "#{text}." })

    def decide(says) = say(says, "Decide under \"What the shop has\": \"This is the product\" or \"Another statue\".")
    # The names before the words of the stored text: a name may have quotation marks of its own.
    def named(details) = details.filter_map { |detail| detail[/Variant "(.+?)" (?:has no|gets no|is created|was not found)/m, 1] || detail[/Variant "(.+?)" /m, 1] }.uniq

    # What a push adds. The dry run says it and sends nothing.
    def push_it = PlainWords.look_and_write(READ_SHOP, WRITE_PRODUCT)
    def click_again = "Press #{READ_SHOP}. If nothing is in the way, click \"Push & activate\" again."
    def settle_first = "Press #{READ_SHOP}: it says what is in the way. When that is settled, come back to the stock. #{PlainWords.write_stock}"
    def variants(details) = named(details).then { |names| names.any? ? "#{PlainWords.quoted(names)} #{names.one? ? 'has' : 'have'}" : "A variant has" }

    # The SKUs before the first colon (Shopify::Maintenance).
    def skus(details) = details.filter_map { |detail| detail[/\A([^:]+):/, 1] }.uniq.to_sentence.presence || "a variant"

    def found_titles(details) = details.filter_map { |detail| detail[/: "(.*?)" \(\w*, gid:/m, 1] }.uniq
    def other(details) = details.first[/\A"(.*?)" \(/m, 1].then { |title| title ? "\"#{title}\" in the shop" : "Another product in the shop" }

    # A value a run can number, and one a person set, which only they change.
    def own_value(what, place, locked:)
      return "You set the #{what} yourself: change it #{place}." if locked

      "#{@c.prepare.upcase_first}: it then gets a #{what} of its own."
    end

    # Whether the SKU the shop's product has is one a person set here, not another variant's.
    def locked_sku?(details)
      taken = details.filter_map { |detail| detail[/ has the SKU (.+?), and /m, 1] }.flat_map { |skus| skus.split(", ") }.map(&:downcase)
      @c.prepared&.variants&.any? { |variant| variant.locked?("sku") && (taken.empty? || taken.include?(variant.sku.to_s.downcase)) }
    end

    def entry(kind, details)
      names = details.filter_map { |detail| detail[/\AThe shop has no .+? "(.+)" \(/, 1] }.uniq
      return say("The shop has no #{kind} of this name.", "Create it in Shopify, then press #{READ_ENTRIES}.") if names.empty?

      say("The shop has no #{names.one? ? kind : kind.pluralize} #{PlainWords.quoted(names)}.",
          "Create #{names.one? ? 'it' : 'them'} in Shopify with exactly #{names.one? ? 'this name' : 'these names'}, then press #{READ_ENTRIES}. Or choose another #{kind} under #{VARIANTS}.")
    end

    def field_name(name) = name.to_s[/[^.]+\z/].to_s.tr("_", " ")

    def left_out(details, why)
      names = details.map { |detail| detail[/\A(?:The shop defines no metafield )?(\S+?)(?::| is a)/, 1] }.compact.map { |name| field_name(name) }
      say("#{why}: #{names.any? ? PlainWords.quoted(names) : 'one of this product'}. It is left out.")
    end
  end
end
