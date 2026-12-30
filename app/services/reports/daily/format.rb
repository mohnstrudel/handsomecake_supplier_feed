module Reports
  module Daily
    # How the mail of the daily report writes what its content holds
    # (DailyReportMailer): times in the time zone the report was built in,
    # money as the admin interface writes it, codes as words. Every value is
    # the stored one; a value that is not known is written as UNKNOWN, never
    # as another value. A helper of the mailer only: it lives here so that
    # the admin interface, which includes every helper of app/helpers, does
    # not get it.
    module Format
      UNKNOWN = "–".freeze
      # What the latest dry run of a push says (Admin::ShopLinks::DRY_RUNS).
      DRY_RUNS = {
        "would_create" => "would create the product",
        "would_complete" => "would complete it",
        "dry_run_blocked" => "blocked",
        "nothing_to_send" => "nothing to send"
      }.freeze

      def report_day(day) = day.strftime("%d.%m.%Y")

      def report_time(value, zone_name)
        return UNKNOWN if value.blank?

        zone = ActiveSupport::TimeZone[zone_name.to_s] || FeedSettings.business_time_zone
        Time.iso8601(value).in_time_zone(zone).strftime("%d.%m.%Y %H:%M")
      end

      def report_value(value) = value.nil? || value == "" ? UNKNOWN : value.to_s

      # A decimal string of the content, as Admin::ImportsHelper#eur writes it.
      def report_eur(value) = value.nil? ? UNKNOWN : "#{number_with_precision(BigDecimal(value), precision: 2, delimiter: ',')} EUR"

      # As Admin::ImportsHelper#usd writes it (Ai::Cost.format).
      def report_usd(value, places = 2) = value.nil? ? UNKNOWN : "#{Ai::Cost.format(value, places)} USD"

      def report_code(code) = code.to_s.tr("_", " ")

      # Why a product waits, or what was in the way of a push, in the words the
      # product's page and the lists use (PlainWords, #118); the row keeps the
      # code. What has no words there (why a step waits) stays a code.
      def report_reason(code)
        words = [ PlainWords::Reasons, PlainWords::Pushes ].detect { |reader| reader::LABELS.key?(code.to_s) }
        words ? words.label(code) : report_code(code)
      end

      # Between semicolons: the words have commas of their own.
      def report_reasons(codes) = codes.blank? ? UNKNOWN : codes.map { |code| report_reason(code) }.join("; ")
      def report_reason_counts(counts) = counts.map { |code, count| "#{report_reason(code)}: #{count}" }.join("; ")

      def report_codes(codes) = codes.blank? ? UNKNOWN : codes.map { |code| report_code(code) }.join(", ")

      # { "a_b" => 2 } as "a b 2, …", or the word for none.
      def report_counts(counts, none: "none") = counts.blank? ? none : counts.map { |name, count| "#{report_code(name)} #{count}" }.join(", ")

      # Why products wait for the scheduled run's drafts, in the words Products
      # filters by (DraftCheck::LABELS): "side product, its turn has
      # not come: 3; …", in the order the run asks them (the stored row keeps
      # none). A code without words here, of another version, stays a code
      # and comes last.
      def report_draft_reasons(counts)
        check = Imports::Automation::DraftCheck
        counts.sort_by { |code, _count| [ check::CODES.index(code) || check::CODES.size, code ] }
              .map { |code, count| "#{check::LABELS.fetch(code) { report_code(code) }}: #{count}" }.join("; ")
      end

      # "and 3 more" under a capped list, or nil.
      def report_more(list)
        more = list["total"].to_i - list["items"].to_a.size
        "and #{more} more" if more.positive?
      end

      def report_state(item) = [ item["state"], (report_code(item["hold"]) if item["hold"]) ].compact.join(", ").presence || UNKNOWN

      # The product's page in the admin interface ("Prepared data"), where
      # its listing is left; links use the mailer's host (APP_HOST).
      def report_admin_url(item) = (admin_product_preparation_url(item["listing_id"]) if item["listing_id"])

      # The supplier catalog with the listings that were old at first sight,
      # those of every period, the last seen first.
      def report_old_listings_url = admin_products_url(flag: "old_at_first_sight", sort: "first_seen")

      def report_shop(shop, zone_name)
        return "not in the shop" if shop.nil?

        origin = shop["origin"] == "created" ? "created by the import" : "a product the shop had"
        return "no longer in the shop (#{origin}), as read #{report_time(shop['read_at'], zone_name)}" if shop["missing"]

        status = shop["status"] ? "#{shop['status']}, as read #{report_time(shop['read_at'], zone_name)}" : "status not read"
        "in the shop (#{origin}): #{status}"
      end

      def report_dry_run(dry_run)
        return UNKNOWN if dry_run.nil?
        return dry_run["pushed"] ? "#{UNKNOWN} (the latest push is no dry run of a push)" : "none yet" if dry_run["verdict"].nil?

        text = DRY_RUNS.fetch(dry_run["verdict"], report_code(dry_run["verdict"]))
        dry_run["blockers"].present? ? "#{text}: #{report_reasons(dry_run['blockers'])}" : text
      end

      # A variant's price: the retail price, or why there is none.
      def report_price(variant) = variant["price_eur"] ? report_eur(variant["price_eur"]) : "no price (#{report_code(variant['price_status'])})"

      # A join of a successor listing in the period, or its undo: who, when,
      # which listing, and what it rested on.
      def report_join(item, zone_name)
        at = report_time(item["at"], zone_name)
        return "join undone by a person, #{at}: listing #{item['listing_id_joined']} has a product of its own again" if item["action"] == "undo_join"

        "joined #{item['automatic'] ? 'by itself' : 'by a person'}, #{at}: reads listing #{item['listing_id_joined']} " \
          "in place of listing #{report_value(item['former_listing_id'])}, on #{report_carried_by(item)}"
      end

      def report_carried_by(item)
        case item["carried_by"]
        when "same_title" then "the same title"
        when "identical_photos" then "#{item['identical']} identical photos"
        when "similar_photos" then "#{item['identical']} identical and #{item['similar']} similar photos"
        when "model" then "the model's comparison (likelihood #{report_value(item['likelihood'])})"
        when "person" then "a person's decision"
        else report_value(item["carried_by"] && report_code(item["carried_by"]))
        end
      end

      # What an open proposal's titles say; a row of version 3 has none.
      REPORT_TITLES = { "same" => "title the same", "differs" => "title differs", "unnamed" => "a title does not name the character" }.freeze

      # An open proposal of a successor listing: the new listing's product
      # and what the evidence says so far.
      def report_successor(item)
        answer = item["answer"]
        model = if answer.nil? then "the model was not asked"
        elsif answer["result"] == "answered" then "the model: #{report_value(answer['same_statue'])}, likelihood #{report_value(answer['likelihood'])}"
        else "the model: #{report_code(answer['result'])}"
        end
        text = "photos #{item['identical']} identical, #{item['similar']} similar; #{model}"
        text = "#{REPORT_TITLES.fetch(item['titles'], report_code(item['titles']))}; #{text}" if item["titles"]
        item["reasons"].present? ? "#{text}; not joined by itself: #{report_codes(item['reasons'])}" : text
      end

      # A product of a list as a line of the text part: its title and state,
      # what the list adds, and the address of its page.
      def report_line(item, extra = nil)
        line = "#{report_value(item['title'])} (#{report_state(item)})"
        line += ": #{extra}" if extra.present?
        url = report_admin_url(item)
        url ? "#{line} <#{url}>" : line
      end

      # A job of the daily run that was not finished when the report was
      # built (Daily::Status#unfinished), and what it came to so far.
      DAILY_JOBS = { "stock_listings" => "the listings behind the stock", "listings" => "the other known listings", "shop_stock" => "the shop's stock" }.freeze
      DAILY_STATUSES = { "waiting" => "not finished yet", "running" => "still running", "failed" => "failed", "blocked" => "stopped, the supplier refused" }.freeze

      # What came of an attempt of the scheduled run, and why, in parts. look:
      # what a person does where its process stopped during the write.
      def report_attempt(item, look)
        parts = [ item["status"] == "unknown" ? "unknown: its process stopped during the write, #{look}" : report_code(item["status"]) ]
        parts << report_reasons(item["codes"]) if item["codes"].present?
        parts
      end

      # What came of the scheduled run's attempt to create a draft.
      def report_draft(item)
        parts = report_attempt(item, "look in the shop for it before anything is pushed")
        parts << item["steps"].map { |step| "#{report_code(step['step'])} #{step['status']}" }.join(", ") if item["steps"].present?
        parts.join("; ")
      end

      # The section "Side products" (version 11 on; #121): the distance the
      # scheduled run keeps between side products, in sentences that say
      # what is so and what to do. The rule's numbers are the stored ones.
      # Whether the section says anything: in a stage that creates drafts
      # always, otherwise only where a product waited out, which is a
      # person's whatever the run does, and then that alone.
      def report_side_products?(side) = report_side_stage?(side) || side.dig("waited_out", "total").to_i.positive?
      def report_side_stage?(side) = side["resting"] != "stage"

      # In a stage that creates drafts, where the run creates none all the
      # same: who ends that, and the label and address of the page for it.
      REPORT_SIDE_RESTING = {
        "shop_not_named" => [ "An owner names the shop on the page \"Settings\", under \"Shop the scheduled run writes to\".", "Settings", "IMPORT_AUTOMATION_SHOP" ],
        "stopped" => [ "An administrator can release the stop on the page \"Products\".", "Products", nil ],
        "no_start_date" => [ "An owner sets the day on the page \"Settings\", under \"First day of new listings\".", "Settings", "IMPORT_AUTOMATION_SINCE" ]
      }.freeze

      # Why no side product goes out now, and what to do; nil where the run
      # creates products, and in a stage that creates none.
      def report_side_resting(side)
        advice, = REPORT_SIDE_RESTING[side["resting"]]
        return nil unless advice

        "The scheduled run creates no products by itself at the moment (#{Imports::Automation::DraftCheck::RESTING.fetch(side['resting'])}), so no side product goes out. " \
          "#{advice} To send a product now, push it yourself."
      end

      # [label, address] of the page that ends it.
      def report_side_resting_link(side)
        _advice, label, key = REPORT_SIDE_RESTING.fetch(side["resting"])
        [ label, key ? admin_setting_url(key) : admin_imports_url(anchor: "automation") ]
      end

      def report_side_rule(side)
        hours = side.dig("rule", "side_every_hours").to_i
        "after #{side.dig('rule', 'mains_between')} main products, or #{hours == 24 ? 'a day' : "#{hours} hours"} after the last side one"
      end

      # While no franchise is main the rule does not hold, and no number of
      # it says anything: a sentence instead. nil where the run creates no
      # products (#report_side_resting says that): nothing has a turn then.
      def report_side_waiting(side)
        return nil unless report_side_stage?(side)
        unless side["in_force"]
          return "No franchise is marked as a main franchise, so the scheduled run does not space side products out. " \
                 "To change that, mark your main franchises on the page \"Franchises\"."
        end
        return nil if side["resting"]

        waiting = side["waiting"].to_i
        return "No side product is waiting for its turn. The scheduled run creates a side product #{report_side_rule(side)}." if waiting.zero?

        "#{waiting} side #{waiting == 1 ? 'product waits for its turn' : 'products wait for their turn'}: the scheduled run creates a side product #{report_side_rule(side)}. " \
          "Nothing to do: to send one earlier, push it yourself."
      end

      # The products that waited out their days: a person's, whatever the
      # rule does now. nil where there are none.
      def report_side_waited(side)
        total = side.dig("waited_out", "total").to_i
        return nil if total.zero?

        "#{total} side #{total == 1 ? 'product' : 'products'} waited #{side.dig('rule', 'wait_days')} days and #{total == 1 ? 'is' : 'are'} yours to decide: " \
          "the scheduled run no longer creates #{total == 1 ? 'it' : 'them'}. " \
          "#{total == 1 ? 'Push it yourself, exclude it, or mark the product itself' : 'Push each yourself, exclude it, or mark that product itself'} as a main product."
      end

      # nil where every franchise is sorted, while the rule does not hold
      # (the number is not stored then), and in a stage that creates none.
      def report_side_franchises(side)
        return nil unless report_side_stage?(side)

        open = side["franchises_not_sorted"].to_i
        return nil unless open.positive?

        "#{open} #{open == 1 ? 'franchise is' : 'franchises are'} not sorted and #{open == 1 ? 'counts' : 'count'} as side. " \
          "Sort #{open == 1 ? 'it' : 'them'} on the page \"Franchises\"."
      end

      # Products with the side products that waited out, and the sorting
      # of the page "Franchises"; links use the mailer's host (APP_HOST).
      def report_waited_out_url = admin_imports_url(draft: "side_waited_out")
      def report_option_words_url = admin_option_words_url

      # The option words that reached the report's number of listings in the
      # period (version 12, #99); nil where none did or the report has no such part.
      def report_option_words(words)
        total = words.to_h["total"].to_i
        return unless total.positive?

        more = total - words["items"].size
        "Since the last report, #{total} option #{'word'.pluralize(total)} the shop has no entry for reached #{words['listings']} listings: " \
          "#{words['items'].map { |name| "\"#{name}\"" }.join(', ')}#{" and #{more} more" if more.positive?}."
      end

      def report_sorting_url = admin_franchises_url(anchor: "sorting")

      # The section "Settings" (version 6 on): a change of an owner switch in
      # the period, or a saved value that is no longer accepted.
      def report_settings?(settings) = settings.present? && (settings["count"].to_i.positive? || settings["invalid"].present?)

      # One change of an owner switch: what was done and the values in effect
      # before and after with their sources; a personal value as "changed".
      def report_setting_change(change, zone_name)
        action = { "saved" => "saved", "cleared" => "cleared", "taken_over" => "taken over from Heroku" }.fetch(change["action"], report_code(change["action"]))
        line = "#{change['key']}#{" (#{change['label']})" if change['label']} #{action} at #{report_time(change['at'], zone_name)}"
        return "#{line}: changed" unless change["values_kept"]

        "#{line}: #{change['old_value'] || 'none'} (#{change['source_before']}) → #{change['new_value'] || 'none'} (#{change['source_after']})"
      end

      # Whether the section of the scheduled drafts says anything: in a stage
      # that creates drafts always, otherwise only where something happened.
      # The stage is the stored one, read against the constant: the mail is
      # rendered from the stored content alone.
      def report_drafts?(drafts)
        FeedSettings::IMPORT_AUTOMATION_DRAFT_STAGES.include?(drafts["stage"]) || drafts["stop"] || drafts["write_stops"].present? ||
          [ drafts["created"], drafts["unfinished"] ].any? { |list| list && list["total"].to_i.positive? }
      end

      # Why products in stock at the supplier are not set to "Released in China" now (version 14 on), in PlaceCheck's words and order.
      def report_place_reasons(counts)
        check = Imports::Automation::PlaceCheck
        counts.sort_by { |code, _count| [ check::CODES.index(code) || check::CODES.size, code ] }
              .map { |code, count| "#{check::LABELS.fetch(code) { report_code(code) }}: #{count}" }.join("; ")
      end

      # Whether the section of the stock the scheduled run keeps says
      # anything (version 7 on): while it is on always, otherwise only where
      # something happened or a product is in doubt.
      def report_scheduled_stock?(stock)
        stock["on"] || stock["stop"] || stock["stock_stops"].present? || stock["written"].to_h.values.sum.positive? ||
          [ stock["unfinished"], stock["in_doubt"], *stock["places"].to_h.values_at("written", "failed", "given_up") ].any? { |list| list && list["total"].to_i.positive? }
      end

      # The same of the prices (version 17 on).
      def report_scheduled_prices?(prices)
        prices["on"] || prices["price_stops"].present? || prices["written"].to_i.positive? ||
          [ prices["unfinished"], prices["in_doubt"], *prices["places"]&.values ].any? { |list| list && list["total"].to_i.positive? }
      end

      # The lists of the section on the prices: [label, list, whether its items are attempts].
      def report_price_lists(prices)
        [
          [ "Not done", prices["unfinished"], true ], [ "Prices in doubt, a person runs \"Check stock and prices\"", prices["in_doubt"], false ],
          [ "Warehouse location written, as a person set it", prices.dig("places", "written"), false ], [ "Warehouse location not written", prices.dig("places", "failed"), false ]
        ].reject { |_label, list, _attempt| list.nil? || list["total"].to_i.zero? }
      end

      # What the scheduled run would write of the prices now, and why the others wait, in PriceCheck's words and order.
      def report_prices_now(now)
        check = Imports::Automation::PriceCheck
        taken = check::KINDS.map { |kind| "#{check::LABELS.fetch(kind)}: #{now[kind].to_i}" }
        waiting = now["by_reason"].to_h.sort_by { |code, _count| [ check::CODES.index(code) || check::CODES.size, code ] }.map { |code, count| "waiting, #{check::LABELS.fetch(code) { report_code(code) }}: #{count}" }
        (taken + waiting).join("; ")
      end

      # Whether the section of the scheduled activations says anything
      # (version 8 on): in the stage activate always, otherwise only where
      # something happened or a draft becomes due.
      def report_activations?(activations)
        activations["on"] || activations["stop"] || activations["activate_stops"].present? ||
          [ activations["activated"], activations["unfinished"] ].any? { |list| list && list["total"].to_i.positive? }
      end

      def report_activation(item) = report_attempt(item, "look in the shop whether it is active").join("; ")
      def report_price_attempt(item) = report_attempt(item, "look at the product's price in the shop").join("; ")
      def report_stock_attempt(item) = report_attempt(item, "look at the product's stock in the shop").join("; ")

      def report_not_found_held(item, zone)
        "#{item['supplier']}: #{item['open']} listings behind the stock answered \"not found\" at once (#{report_time(item['at'], zone)}), " \
          "which points to an outage or a change at the supplier. None was read again that day; each is read once a day as before."
      end

      def report_daily_job(job)
        what = "#{DAILY_JOBS.fetch(job['job'], report_code(job['job']))}: #{DAILY_STATUSES.fetch(job['status'], report_code(job['status']))}"
        job["error_class"] ? "#{what} (#{job['error_class']})" : what
      end
    end
  end
end
