module PlainWords
  # What the preparation found (docs/IMPORT.md, "What a person reads"): the
  # reasons it waits for, what excludes a product, and its notes. One method
  # per code; each reads the stored texts of that code and nothing else but
  # the state of the product, which says what a sentence may send to.
  class Reasons
    # What each code is called: on the badges and lists, and as the heading of its sentence.
    LABELS = {
      # What excludes a product.
      "supplier_delisted" => "No longer at the supplier", "action_figure" => "An action figure", "below_minimum_price" => "Too cheap for the shop",
      "explicit_content" => "Shows what the shop does not sell", "not_a_statue" => "Not a statue", "manual_exclusion" => "Excluded by a person",
      "joined" => "Joined into another product",
      # What waits.
      "supplier_listing_gone" => "The supplier's listing is gone", "no_variants" => "No variant with a price", "full_price_unknown" => "Full price missing",
      "currency_not_usd" => "Price not in US dollars", "manual_price_required" => "Price missing", "shipping_cost_required" => "Shipping cost missing",
      "variant_values_missing" => "Edition, colour or scale missing", "variant_values_unconfirmed" => "Edition or colour not certain",
      "variant_option_unresolved" => "Option not understood", "no_images" => "No image", "no_approved_image" => "No image approved",
      "images_need_review" => "Images to decide on", "few_images_left" => "Few images left", "analysis_refused" => "Not looked at by the AI",
      "product_type_unclear" => "Maybe not a statue", "model_concerns" => "Something to look at", "franchise_unknown" => "Franchise missing",
      "franchise_unconfirmed" => "Franchise not confirmed", "franchise_conflict" => "Two possible franchises", "franchise_uncertain" => "Franchise not certain",
      "character_missing" => "Character missing", "character_unconfirmed" => "Character not certain", "many_characters" => "Several characters",
      "studio_missing" => "Studio missing", "possible_duplicate" => "SKU already used", "sku_incomplete" => "SKU missing", "sku_not_unique" => "Same SKU twice",
      "copy_refused" => "Description missing", "copy_length" => "Length of the description", "copy_money_amount" => "Money amount in the description",
      "translation_refused" => "Translations missing", "translation_incomplete" => "Translation incomplete", "successor_undecided" => "Maybe in the shop already",
      "manual_review" => "Review asked for by a person",
      # Notes.
      "variants_below_minimum" => "Variants left out", "variant_values_proposed" => "Edition and colour filled in", "manual_shipping_unused" => "Shipping cost not used",
      "price_kept" => "Price kept", "images_excluded" => "Images left out", "images_not_fetched" => "Images not loaded", "versions_in_photos" => "What the photos show",
      "release_date_assumed" => "Release date assumed", "theme_in_sku" => "Theme in the SKU", "number_in_sku" => "Number in the SKU",
      "version_lines_missing" => "A letter without an explanation", "version_lines_outdated" => "A line that no longer fits",
      "image_place_gone" => "Image place free again", "image_order_kept" => "Supplier's image order kept", "image_order_chosen" => "Image order chosen"
    }.freeze

    # Ai::ContentRules::PRODUCT_EXCLUSIONS in words.
    CONTENT = {
      "explicit_sexual_act" => "an explicit sexual act", "tentacle_sexual_act" => "a sexual act with tentacles", "sexualised_minor" => "a minor in a sexualised way"
    }.freeze
    LANGUAGES = PreparedVersionLine::LANGUAGES
    SAVE = "and save".freeze
    LINES = "\"What the letters stand for\"".freeze

    # The findings of a list of stored entries: entries of one code and one
    # standing (open, accepted) together, in the order of the list. look_up:
    # false for a list of products (Context).
    def self.call(entries, prepared: nil, look_up: true)
      reasons = new(prepared, look_up: look_up)
      entries.group_by { |entry| [ entry["code"].to_s, entry["acknowledged"] == true, entry["acknowledged_by"] ] }.map { |(code, *), own| reasons.finding(code, own) }
    end

    def self.label(code) = LABELS.fetch(code.to_s) { code.to_s.humanize }

    def initialize(prepared, look_up: true) = @c = Context.new(prepared: prepared, look_up: look_up)

    def finding(code, entries)
      details = entries.map { |entry| entry["detail"].to_s.strip }
      sentences = LABELS.key?(code) ? Array(public_send(code, details)) : [ say(self.class.label(code) + ".") ]
      Finding.new(code: code, label: self.class.label(code), sentences: sentences, entries: entries)
    end

    # --- what excludes a product

    def supplier_delisted(_) = say("The supplier no longer lists this product, so it is left out.", nothing)

    def action_figure(details)
      named = details.first[/\AThe listing calls it an action figure: (.+)\z/m, 1]
      say("The supplier calls it an action figure#{" (\"#{named}\")" if named}, and the shop does not sell those.", nothing)
    end

    def below_minimum_price(details)
      usd = details.first[/less than (\d+) USD/, 1]
      say("Every variant costs less than #{usd ? "#{usd} USD" : 'the lowest price the shop takes'} at the supplier.", nothing)
    end

    def explicit_content(details)
      seen = details.first.split(", ").filter_map { |code| CONTENT[code] }
      say(seen.any? ? "The image check found #{seen.to_sentence}. The shop does not sell that." : "The image check found something the shop does not sell.", nothing)
    end

    def not_a_statue(details)
      type = seen_type(details.first[/\AThe model sees: (.+)\.\z/, 1])
      say("In the photos this is not a statue#{": the AI sees \"#{type}\"" if type}.", nothing)
    end

    def manual_exclusion(details)
      note = details.first.presence unless details.first == "Excluded by a person."
      say("A person excluded this product#{note ? ": #{said(note)}" : '.'}", "To import it after all, press \"Release\".")
    end

    def joined(_) = say("This listing now belongs to another product of the shop.", "To undo that, press \"Undo\" on that product's page.")

    # --- the supplier's data

    def supplier_listing_gone(_) = say("The supplier's listing of this product no longer exists.", "If you do not want the product any more, press \"Exclude from the import\" under \"More\".")
    def no_variants(_) = say("The supplier's listing has no variant with a price.", fetch)

    def full_price_unknown(details)
      names = labels(details)
      say("The supplier names no full price#{" for #{PlainWords.quoted(names)}" if names.any?}. A price is never made from the deposit alone.", fetch)
    end

    def currency_not_usd(details)
      names = labels(details)
      say("The supplier's price#{" of #{PlainWords.quoted(names)}" if names.any?} is not in US dollars, and the app cannot calculate with it.", fetch)
    end

    def variants_below_minimum(details)
      names = labels(details)
      say("#{names.any? ? PlainWords.quoted(names) : 'Some variants'} #{names.one? ? 'is' : 'are'} left out, because #{names.one? ? 'it costs' : 'they cost'} too little at the supplier.")
    end

    # --- prices

    def manual_price_required(details)
      names = before_number(details)
      from = details.first[/from (\d+) USD on/, 1]
      says = "#{names.any? ? PlainWords.quoted(names) : 'A variant'} #{names.size > 1 ? 'cost' : 'costs'} #{from ? "#{from} USD or more" : 'a lot'} at the supplier. The app sets no price for that."
      say(says, "Enter \"Price EUR\" of #{names.size > 1 ? 'each' : 'the variant'} under #{VARIANTS}.")
    end

    def shipping_cost_required(details)
      names = before_number(details)
      say("The shipping cost#{" of #{PlainWords.quoted(names)}" if names.any?} is missing, so the app does not know what #{names.size > 1 ? 'they cost' : 'it costs'} you.",
          "Enter \"Shipping EUR\" of #{names.size > 1 ? 'each' : 'the variant'} under #{VARIANTS}.")
    end

    def manual_shipping_unused(details)
      names = before_number(details)
      from = details.first[/again from (\d+) USD on/, 1]
      say("The shipping cost you entered#{" for #{PlainWords.quoted(names)}" if names.any?} is not used now#{": below #{from} USD the app knows the shipping cost itself" if from}.")
    end

    def price_kept(details)
      details.map do |detail|
        found = detail.match(/\A(?<name>.+): the calculation gives (?<now>\d+) EUR; the price stays at (?<kept>\d+) EUR\.\z/m)
        next say("A new calculation gives a lower price. A price never goes down by itself, so it stays.") unless found

        say("\"#{found[:name]}\" would cost #{found[:now]} EUR now. A price never goes down by itself, so it stays at #{found[:kept]} EUR.")
      end
    end

    # --- edition, colour, scale

    def variant_values_missing(details)
      details.flat_map { |detail| Variants.call(detail, @c) || say("Edition, colour or scale of the variants is not clear.", "Choose them under #{VARIANTS}.") }
    end

    def variant_values_unconfirmed(details)
      details.flat_map { |detail| Variants.call(detail, @c) || say("The app is not certain about edition or colour of the variants.", @c.accept("Check them under #{VARIANTS}", "they are right")) }
    end

    def variant_option_unresolved(_) = say("The app does not understand one of the supplier's options.", @c.accept("Check edition and colour under #{VARIANTS}", "they are right"))
    def variant_values_proposed(_) = say("The app filled in edition and colour from the supplier's options.")

    # --- images

    def no_images(_) = say("The supplier's listing has no image.", fetch)

    def no_approved_image(details)
      total = details.first[/None of the (\d+) images/, 1]
      says = total == "1" ? "The only image may not be used in the shop." : "#{total ? "None of the #{total} images" : 'No image'} may be used in the shop."
      say(says, @c.approve_an_image)
    end

    def images_need_review(details)
      found = details.first.match(/\A(\d+) of (\d+) images/)
      says = found ? "#{found[1]} of #{found[2]} images #{found[1] == '1' ? 'needs' : 'need'} your decision." : "Some images need your decision."
      say(says, "Choose \"Approve\", where it is offered, or \"Leave out\" at each of them in the \"Gallery\".")
    end

    def few_images_left(details)
      found = details.first.match(/excluded (\d+) of (\d+) images; (\d+)/)
      says = found ? "The image check left out #{found[1]} of #{found[2]} images. #{found[3]} can be used." : "The image check left out most of the images."
      say(says, @c.accept("Look at the \"Gallery\"", "the images that are left are enough"))
    end

    def images_excluded(details)
      found = details.first.match(/left out (\d+) of (\d+) images/)
      say(found ? "The image check left out #{found[1]} of #{found[2]} images." : "The image check left out some images.")
    end

    def images_not_fetched(details)
      found = details.first.match(/\A(\d+) of (\d+) images/)
      say("#{found ? "#{found[1]} of #{found[2]} images" : 'Some images'} could not be loaded this time. What the image check said about them before still counts.")
    end

    def image_place_gone(details)
      details.map do |detail|
        place = detail[/a person placed (first|second)/, 1]
        say("The image you placed #{place ? "#{place} " : ''}in the shop is no longer there. The app chooses that place again.")
      end
    end

    def image_order_kept(details)
      why = case details.first
      when /refused/ then "The AI did not describe the photos."
      when /cut off or garbled/ then "The AI's answer about the photos could not be used."
      when /is gone at the supplier/ then "A photo could not be loaded."
      when /No photo shows the whole statue/ then "No photo clearly shows the whole statue."
      end
      say([ why, "The images stay in the supplier's order." ].compact.join(" "))
    end

    # Which image is first, which second, and why: plain as it was stored.
    def image_order_chosen(details) = say(details.first.presence || "The app chose the first two images for the shop.")

    # --- what the AI saw

    def analysis_refused(_) = say("The AI did not look at this product, so nobody checked what the photos show.", @c.accept("Look at the photos, the character and the franchise yourself", "all is right"))

    def product_type_unclear(details)
      type = seen_type(details.first[/\AThe model sees: (.+?) \(/, 1])
      say("The AI is not sure that this is a statue#{": it may be \"#{type}\"" if type}.", @c.accept("Look at the photos", "it belongs in the shop"))
    end

    # The AI's own words, one line each (Admin::ProductHelper#point): only what to do is said here.
    def model_concerns(_) = say("The AI found a possible problem, listed below.", @c.accept("Compare it with the photos", "nothing is wrong"))

    def versions_in_photos(details) = say(details.first.presence || "The AI described the versions in the photos.")

    # --- franchise and character

    def franchise_unknown(_) = say("No franchise was found for this product.", "Choose it in the field \"Franchise\" #{SAVE}.")

    def franchise_unconfirmed(details)
      name = details.first[/\A"(.+)" is not a franchise of the shop yet/, 1]
      say("#{name ? "\"#{name}\"" : 'The franchise'} is not confirmed as a franchise of the shop yet.", "Confirm it on the page \"Franchises\", or choose another one in the field \"Franchise\".")
    end

    def franchise_conflict(details)
      found = details.first.match(/\AThe listing says (?<listing>.+), the model recognised (?<seen>.+)\.\z/)
      say(found ? "The supplier says \"#{found[:listing]}\", the AI sees \"#{found[:seen]}\"." : "The supplier and the AI name different franchises.", @c.accept("Check the field \"Franchise\""))
    end

    def franchise_uncertain(details)
      found = details.first.match(/\APossibly (?<name>.+), recognised as (?<seen>.+)\.\z/)
      says = found ? "The name \"#{found[:seen]}\" may mean the franchise \"#{found[:name]}\". The app is not sure." : "The AI is not sure about the franchise."
      return say(says, "Choose it in the field \"Franchise\" #{SAVE}.") if @c.prepared && @c.prepared.franchise.nil?

      say(says, @c.accept("Check the field \"Franchise\""))
    end

    def character_missing(_) = say("No character was found for this product.", "Enter it in the field \"Character\" #{SAVE}.")
    def studio_missing(_) = say("The supplier names no studio.", "Enter it in the field \"Studio / manufacturer\" #{SAVE}.")

    def character_unconfirmed(details)
      name = details.first[/the supplier's wording is used: (.+)\.\z/, 1]
      say("The AI did not recognise the character#{", so the supplier's words are used: \"#{name}\"" if name}.", @c.accept("Check the field \"Character\""))
    end

    def many_characters(details)
      found = details.first.match(/\A(\d+) characters were recognised: (.+)\.\z/)
      say(found ? "The AI sees #{found[1]} characters: #{found[2]}." : "The AI sees several characters.", @c.accept("Check the field \"Character\""))
    end

    # --- title, SKU, date

    def release_date_assumed(details)
      date = details.first[/(\d{4}-\d\d-\d\d) stands in for it/, 1]
      say("The supplier names no release date#{", so #{date} is used" if date}.")
    end

    def theme_in_sku(details)
      theme = details.first[/\A"(.+)" tells this statue apart/, 1]
      say("The SKU contains #{theme ? "\"#{theme}\"" : 'the theme'} to tell it apart from this character's other statue.")
    end

    def number_in_sku(details)
      skus = details.first[/numbered(?: \d+\.0)? \((.+)\)\.\z/, 1]
      say("The shop has another statue with the same SKU or title, so this one got a number#{": #{skus}" if skus}.")
    end

    def possible_duplicate(details)
      found = details.first.match(/\AThe SKU is already in use: (?<used>.+?)\. If this is another statue of the character, finish the review: its SKU is proposed as (?<proposed>.+)\. If it is the same statue/)
      return say("Another product already has a SKU of this one.", @c.accept("Compare the two products", "this is another statue")) unless found

      used = found[:used].scan(/(\S+) \((?:prepared product \d+|[^()]*)\)/).flatten.presence || [ found[:used] ]
      others = @c.look_up? ? PreparedProduct.where(id: found[:used].scan(/\(prepared product (\d+)\)/).flatten.uniq).order(:id).filter_map { |other| other.title.presence }.uniq : []
      proposed = found[:proposed].split(", ")
      todo = if @c.finishable? then "If it is another statue, press #{FINISH}: this one then keeps the new #{'SKU'.pluralize(proposed.size)} #{few(proposed)}. If it is the same statue, press \"Exclude from the import\" under \"More\"."
      else "Compare the two products."
      end
      say("#{others.any? ? PlainWords.quoted(others) : 'Another product'} already #{others.size > 1 ? 'have' : 'has'} the #{'SKU'.pluralize(used.size)} #{few(used)}.", todo)
    end

    def sku_incomplete(details)
      text = details.first
      if text.include?("every numbered one up to")
        return say("Another statue has this title, and all its numbered versions (2.0, 3.0…) are taken.", "Enter a title of your own in the field \"Title\" #{SAVE}.") if text.start_with?("The title is")

        return say("Other products use this SKU and all its numbered versions (2.0, 3.0…).", "Enter a SKU of your own under #{VARIANTS}.")
      end

      missing = text[/\ANo SKU without (.+)\.\z/, 1]
      return say("The app cannot make a SKU from the edition and the scale of the variants.", "Enter a SKU of your own under #{VARIANTS}.") if missing.nil? || missing.include?("that a SKU can name")

      editions = missing[/the edition of (.+)\z/, 1]
      fields = [ ("\"Studio / manufacturer\"" if missing.include?("the studio")), ("\"Character\"" if missing.include?("the character")) ].compact
      todo = if fields.any? && editions then "Fill in #{fields.to_sentence}, and choose the edition under #{VARIANTS}."
      elsif fields.any? then "Fill in #{fields.to_sentence} #{SAVE}."
      else "Choose the edition under #{VARIANTS}."
      end
      say("The app cannot make the SKU yet. Missing: #{missing.sub(/the edition of (.+)\z/) { "the edition of #{PlainWords.quoted(editions.split(', ').map(&:strip))}" }}.", todo)
    end

    def sku_not_unique(details)
      skus = details.first[/would share (.+)\.\z/, 1]
      say("Several variants would get the same SKU#{": #{few(skus.split(', '))}" if skus}.", "Give each its own edition, colour or SKU under #{VARIANTS}.")
    end

    # --- description and translations

    def copy_refused(_) = say("The AI wrote no description.", "Write it under \"Descriptions\" #{SAVE}.")

    def copy_length(details)
      found = details.first.match(/has (\d+) words; (\d+) to (\d+) are wanted/)
      say(found ? "The English description has #{found[1]} words. It should have #{found[2]} to #{found[3]}." : "The English description is too short or too long.", @c.accept("Read it under \"Descriptions\""))
    end

    def copy_money_amount(details)
      found = details.first[/\AThe description names .+?: (.+)\. Correct the description where/m, 1]
      say("The description names an amount of money#{": #{found}" if found}. Customers must not read a price there.", @c.accept("Correct it under \"Descriptions\" #{SAVE}", "it is not a price"))
    end

    def translation_refused(_) = say("The AI did not translate the description.", @c.accept("Write German and French under \"Descriptions\"", "you want to go on without them"))

    def translation_incomplete(details)
      details.map do |detail|
        if (found = detail.match(/\AWhat (?<said>.+) stands? for has no usable (?<language>\w+) translation:/m))
          say("In #{found[:language]} there are no words yet for what #{found[:said]} #{found[:said].match?(/\) and /) ? 'stand' : 'stands'} for, so customers read the English ones.", @c.accept("Write them under #{LINES}", "the English words are fine"))
        else
          # A translation that lacks a part is not kept (Steps::TranslateDescription): there is none at all.
          names = detail[/\AIncomplete: (.+)\.\z/, 1].to_s.split(", ").map { |code| LANGUAGES.fetch(code, code) }
          say("There is no #{names.any? ? names.to_sentence(two_words_connector: ' and no ', last_word_connector: ' and no ') : 'translated'} text: the AI's translation was not complete.",
              @c.accept("Write it under \"Descriptions\" #{SAVE}", "customers may read the English text there"))
        end
      end
    end

    # --- what the letters stand for

    def version_lines_missing(details)
      details.map do |detail|
        if (called = detail[/the supplier calls the extra "(.+)", which names no thing/m, 1])
          say("The description does not say what \"Exclusive\" adds. The supplier only writes \"#{called}\".", "Write it under #{LINES}.")
        else
          letters, verb = detail.match(/\AThe description does not say what (.+?) (stands?) for/m)&.captures || [ "a letter", "stands" ]
          say("The description does not say what #{letters} #{verb} for.", "Write it under #{LINES}.")
        end
      end
    end

    def version_lines_outdated(details)
      details.map do |detail|
        lines = detail[/the lines? of (.+?) (?:when|for another English line)/m, 1] || "a letter"
        many = lines.include?(" and ")
        why = if detail.include?("for another English line") then many ? "the English lines changed since" : "the English line changed since"
        else many ? "the letters now belong to other variants" : "the letter now belongs to other variants"
        end
        say("The #{many ? 'lines' : 'line'} a person wrote for #{lines} may no longer fit: #{why}. #{many ? 'They are' : 'It is'} kept, but the shop does not get #{many ? 'them' : 'it'}.",
            "Tick \"Still right\" under #{LINES}, or change the #{many ? 'lines' : 'line'}. Then press \"Save lines\".")
      end
    end

    # --- a listing that may be in the shop already

    def successor_undecided(details)
      return say("The app found a product of the shop that may be the same statue. That question was closed before it was answered.", "#{@c.prepare.upcase_first}. The app then looks again.") unless @c.successor_open?

      details.map do |detail|
        title = detail[/\AMay be the successor of prepared product \d+ \("(.+?)"\), /m, 1]
        say("This may be the same statue as #{title ? "\"#{title}\"" : 'a product'} in the shop, listed again by the supplier.",
            "Compare them under \"A successor listing\" and press \"The same statue: join\" or \"Another statue\".")
      end
    end

    def manual_review(details)
      note = details.first.presence unless details.first == "Flagged for review."
      say("A person asked for a look#{note ? ": #{said(note)}" : '.'}", @c.finishable? ? "When you have looked, press #{FINISH}." : "When you have looked, press #{FINISH} once the preparation is complete.")
    end

    private

    def say(says, todo = nil) = Sentence.new(says: says, todo: todo)
    # What a person wrote, quoted, with one full stop; a quotation within it in single marks.
    def said(note) = "\"#{note.delete_suffix('.').tr('"', "'")}\"."

    # What the AI took it for, where that is the name of a thing (Ai::Prompts::ProductAnalysis).
    def seen_type(type) = (type unless %w[statue unclear other].include?(type))
    # The first of a list of SKUs, and how many more.
    def few(skus) = skus.size > 3 ? "#{skus.first(2).join(', ')} and #{skus.size - 2} more" : skus.to_sentence
    def nothing = "There is nothing to do."
    # Reading the listing again prepares nothing: the wait ends with the preparation.
    def fetch = "Press #{FETCH} to see whether that changed. When it is done, #{@c.prepare}."

    # The variants' names as Steps::ReadVariants joins them.
    def labels(details) = details.flat_map { |detail| detail.split("; ") }.reject(&:empty?)

    # The names before ": 1234.0 USD at the supplier" (Steps::CalculatePrices).
    def before_number(details) = details.filter_map { |detail| detail[/\A(.+?): \d[\d.]* USD at the supplier/m, 1] }
  end
end
