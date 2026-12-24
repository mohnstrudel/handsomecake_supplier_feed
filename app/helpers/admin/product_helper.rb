module Admin
  # The words of a product's page (#77, PR 4; docs/design/README.md, "The
  # product page"): the label under the title, the mark of where a
  # prepared value comes from, the one main action beside the title, and the
  # open points in their groups. What it reads comes from Admin::ProductHead,
  # the prepared product and Shopify::Overview; it decides nothing a decision
  # or a push would not check again.
  module ProductHelper
    include ImportsHelper

    # The steps of the preparation that ask a model (they call
    # require_model!; spec/helpers/admin/product_helper_spec.rb reads the
    # step classes and fails where one is missing). The analysis is complete
    # only once each of them ran.
    MODEL_STEPS = %w[image_review variant_values version_lines successor analysis franchise copy translation image_order].freeze

    # The open reasons that are a model's finding, listed apart from what a
    # person has to settle (docs/IMPORT.md names each code).
    AI_CODES = %w[
      model_concerns product_type_unclear analysis_refused franchise_conflict franchise_uncertain character_unconfirmed many_characters
      copy_refused copy_length copy_money_amount translation_refused translation_incomplete variant_values_unconfirmed
    ].freeze

    # What "Finish review" settles: the doubts a person may accept, and the
    # review a person asked for (Imports::Decisions#finish_review).
    SETTLED_BY_FINISHING = (Imports::State::ACKNOWLEDGEABLE + %w[manual_review]).freeze
    FINISHING = "Accepts the doubts under \"What was found\". What is missing stays open.".freeze

    # Where a blocker of the product's latest push is settled (#97): an
    # anchor of the tab "Prepared data", each a literal id in
    # app/views/admin/preparations, and the words of the link. A code that
    # is not here is settled in the shop, or by reading the shop again.
    BLOCKER_SECTIONS = {
      "sku_in_shop" => "shop-has", "title_in_shop" => "shop-has", "similar_in_shop" => "shop-has",
      "franchise_not_in_shop" => "shop-entries", "warehouse_location_not_in_shop" => "shop-entries", "references_missing" => "shop-entries",
      "references_outdated" => "shop-entries", "option_value_missing" => "shop-entries", "variants_indistinct" => "shop-entries",
      "no_variant" => "shop-entries", "sku_missing" => "shop-entries", "price_missing" => "shop-entries", "cost_missing" => "shop-entries",
      "no_image" => "images", "description_missing" => "descriptions", "studio_missing" => "field-studio"
    }.freeze
    BLOCKER_WORDS = {
      "sku_in_shop" => "Decide what the shop has", "title_in_shop" => "Decide what the shop has", "similar_in_shop" => "Decide what the shop has",
      "franchise_not_in_shop" => "Read the shop\u2019s entries", "warehouse_location_not_in_shop" => "Read the shop\u2019s entries",
      "references_missing" => "Read the shop\u2019s entries", "references_outdated" => "Read the shop\u2019s entries",
      "option_value_missing" => "Set variant values", "variants_indistinct" => "Set variant values", "no_variant" => "Check variants",
      "sku_missing" => "Check SKUs", "price_missing" => "Set price", "cost_missing" => "Enter shipping cost",
      "no_image" => "Review images", "description_missing" => "Write description", "studio_missing" => "Enter studio"
    }.freeze

    # The colour of a cell's icon by its tone (decoration: the line says the result).
    CARD_TONES = {
      ai: "text-primary", success: "text-success-ink", info: "text-info-ink", review: "text-review-ink", error: "text-error-ink", neutral: "text-muted"
    }.freeze
    LOCKED = "You changed this value. No later run and no model overwrites it.".freeze

    # One of the three cells of the label under the title that say how the
    # work stands: its label, its one line, its tone, where it leads and its
    # icon. "Review" has a neutral one: "sparkles" is the origin "Model" on
    # this page, and stands here only while the open finding is a model's.
    Card = Data.define(:label, :line, :tone, :path, :glyph) do
      # Its link by itself, for a screen reader: "Images: 3 of 3 approved."
      def name = "#{label}: #{line.gsub(' / ', ' of ')}"
    end
    # The form of "Push & activate" in the section "Shop" (#97): its one
    # button, and the main action that shows it a second time (form=).
    CHAIN_FORM = "push-and-activate-form".freeze

    # The main action beside the title. kind: :button (a form that posts,
    # one of the page's own buttons shown a second time), :link (a GET:
    # an anchor of the page, or the page that confirms a push), :confirm
    # (the button of "Push & activate", for the form of the section "Shop":
    # path is that form's id) or :badge (no action, a word on what is
    # happening).
    Action = Data.define(:label, :path, :method, :params, :kind, :primary, :title, :disabled) do
      def initialize(label:, path: nil, method: :post, params: nil, kind: :button, primary: true, title: nil, disabled: false)
        super
      end
    end

    # One line of the open points (#118): what a code is called, what is
    # missing and what to do, as [ [ sentence, … ], what to do ] (PlainWords),
    # the AI's own words where it named something, where that is settled,
    # and, for the folded part, the code with what was stored.
    Point = Data.define(:code, :words, :sayings, :lines, :path, :action, :accepted_by, :steps, :details)
    OpenPoints = Data.define(:excluded, :to_settle, :findings, :errors, :accepted, :notes) do
      def any? = [ excluded, to_settle, findings, errors, accepted, notes ].any?(&:any?)
      def open? = [ excluded, to_settle, findings, errors ].any?(&:any?)

      # How many lines stand open, for the tape. Not "of n": what was settled is not kept here.
      def count = [ excluded, to_settle, findings, errors ].sum(&:size)

      # Whether a person is asked for something: the tape over the title
      # (UiHelper#tape_title). Of an excluded product nobody is asked anything.
      def waiting? = excluded.none? && [ to_settle, findings, errors ].any?(&:any?)
    end

    # ------------------------------------------------------------ the label

    # "Analysis complete." stands only where nothing is excluded, failed,
    # open, waiting or not run.
    def ai_review_card(head, tab: :prepared)
      prepared = head.prepared
      steps = head.steps
      card = ->(line, tone, anchor = nil, glyph: "search") { Card.new(label: "Review", line: line, tone: tone, path: page_anchor(head, tab, anchor), glyph: glyph) }
      return card.call("Not run.", :neutral) unless prepared

      if prepared.excluded?
        first = prepared.exclusion_reasons.first
        return card.call(first ? "Excluded: #{reason_words(first['code'])}." : "Excluded.", :error, "open-points")
      end
      failed = steps.detect(&:failed?)
      return card.call("Failed at #{PlainWords.step(failed.name)}.", :error, "steps") if failed

      if (reason = main_reason(prepared))
        more = more_reasons(prepared, reason)
        return card.call("#{reason.label}#{" +#{more} more" if more.positive?}", :review, reason.anchor || "open-points",
                         glyph: AI_CODES.include?(reason.code.to_s) ? "sparkles" : "search")
      end
      blocked = steps.detect(&:blocked?)
      pending_anchor = open_points(prepared, steps).any? ? "open-points" : nil
      return card.call("Pending: #{blocked_reason_text(blocked.blocked_reason) || 'waits'}.", :info, pending_anchor) if blocked
      return card.call("Pending: being prepared\u2026", :info, pending_anchor) if prepared.run_pending?

      ran = steps.select { |step| step.succeeded? || step.skipped? }.map(&:name)
      return card.call("Not run.", :neutral, pending_anchor) if (MODEL_STEPS - ran).any?

      card.call("Analysis complete.", :ai)
    end

    def image_review_card(head, tab: :prepared)
      counts = head.image_counts
      path = page_anchor(head, tab, "images")
      if counts.total.zero?
        step = head.steps.detect { |candidate| candidate.name == "image_review" }
        line = step&.blocked? ? "Pending: #{blocked_reason_text(step.blocked_reason)}." : "Not run."
        return Card.new(label: "Images", line: line, tone: step&.blocked? ? :info : :neutral, path: path, glyph: "image")
      end

      line = [ "#{counts.approved} / #{counts.total} approved.", ("#{counts.to_decide} to decide." if counts.to_decide.positive?),
               ("#{counts.excluded} excluded." if counts.excluded.positive?) ].compact.join(" ")
      tone = if counts.approved.zero? then :error elsif counts.to_decide.positive? then :review else :success end
      Card.new(label: "Images", line: line, tone: tone, path: path, glyph: "image")
    end

    # The model work of the listing, as the tab "History" counts it; the calls themselves are there (#ai-calls).
    def ai_usage_card(head)
      usage = head.usage
      line = if usage.calls.zero? && usage.cached.zero? then "No calls."
      else "#{pluralize(usage.calls, 'call')} \u00b7 #{usage.cached} cached \u00b7 #{usd(usage.cost)}"
      end
      Card.new(label: "Model cost", line: line, tone: :info, path: "#{history_admin_product_path(head.product)}#ai-calls", glyph: "cpu")
    end

    # ------------------------------------------------------------ the marks

    # The word and the icon of a stored origin (PreparedFields::ORIGINS):
    # "Rule" for what the code worked out, a title, a SKU or a price.
    ORIGIN_MARKS = {
      "supplier" => [ "truck", "Supplier", "Read from the supplier's listing" ],
      "derived" => [ "ruler", "Rule", "Worked out by a rule of the app" ],
      "model" => [ "sparkles", "Model", "Written or recognised by a model" ],
      "manual" => [ "user-round", "Person", "Set by a person" ]
    }.freeze

    # Where a prepared value comes from, after its label, as a word. It
    # reads the field's stored origin and whether it is locked, and nothing
    # else: the lock stands only at a locked field.
    # unlock: the address that hands the field back (a product's field).
    def origin_mark(record, field, unlock: nil, busy: false)
      if record.locked?(field)
        mark = locked_mark
        return mark unless unlock

        button = button_to("Unlock", unlock, method: :patch, class: "origin-unlock", disabled: busy, title: "Hands the field back to the automatic preparation",
                                                form: { class: "inline-flex" })
        return safe_join([ mark, button ], " ")
      end

      return unless (origin = record.origin_of(field))

      symbol, word, title = ORIGIN_MARKS.fetch(origin)
      tag.span(safe_join([ icon(symbol), word ]), class: [ "origin", ("origin-ai" if origin == "model") ], title: title)
    end

    # The four origins as the table "Prepared data" explains them: each pill
    # as it stands beside a value.
    def origin_legend
      safe_join(ORIGIN_MARKS.map do |origin, (symbol, word, title)|
        tag.span(safe_join([ icon(origin == "manual" ? "lock" : symbol), word ]),
                 class: [ "origin", { "model" => "origin-ai", "manual" => "origin-locked" }[origin] ], title: origin == "manual" ? LOCKED : title)
      end, " ")
    end

    # A value a person set, which no later run overwrites.
    def locked_mark = tag.span(safe_join([ icon("lock"), "Person" ]), class: "origin origin-locked", title: LOCKED)

    # Where a line of "What the letters stand for" has its text from, in
    # words (#117): what the step stored of its source, or that a person
    # wrote it. row: the label's PreparedVersionLine, or nil where it has
    # none; label: of the field, for a label without a row.
    def version_line_source(row, label: row&.label, written: true, outdated: false)
      if outdated
        return "Written by a person when #{row.label} was on other variants than now: it is kept and not sent. Tick “Still right”, change the line, or unlock it."
      end
      if row&.locked?("text")
        return row.text.present? ? "Written by a person." : "Left empty by a person: the description gets no line for it."
      end
      return "Not written yet: the preparation writes the lines on its next run (“Prepare again”)." unless written
      return nothing_says(label) if row.nil? || row.text.blank?

      details = row.details.to_h
      case row.source
      when "option" then "From the supplier's option “#{details['option']}”: “#{details['value']}”."
      when "description" then "From line #{Array(details['lines']).to_sentence} of the supplier's description, for “#{details['value']}” of the option “#{details['option']}”."
      when "photos"
        "From #{line_photos(row)}, read by a model: “#{details['value']}” of the option “#{details['option']}”. " \
          "Check it, and change the line where it is wrong."
      when "letters" then "From “#{details['value']}” of the supplier's option “#{details['option']}”: the letters of the set, joined by each language's own word."
      else "Written by the preparation."
      end
    end

    # What becomes of the released lines of a product the shop has, as one
    # sentence (docs/IMPORT.md, "Products the shop has"). release:
    # Imports::VersionLineRelease, whose facts say what the last reading of
    # the shop found.
    def version_lines_release_state(release, prepared = nil)
      return "Not released: no push sends these lines." unless release.released?
      return "This product was linked to another product of the shop after #{release.by} released the lines, so no push sends them. Look at them, then release them again." unless release.same_product?
      return "The lines changed after #{release.by} released them, so no push sends them. Look at them, then release them again." unless release.same?
      return "Released by #{release.by}, but no push sends them now: #{release.refusal}" if release.refusal

      return "Released by #{release.by}. The shop's description has these lines." if release.complete?

      why = release.found["problems"].to_a.reject { |problem| problem["code"] == "version_lines_release_outdated" }
      if why.any?
        return [ "Released by #{release.by}, but a push does not add #{release.done.value?(Imports::VersionLineRelease::THERE) ? 'them everywhere' : 'them'}.", *PlainWords::Pushes.call(why, prepared: prepared).flat_map { |finding| finding.sentences.map(&:to_s) } ].join(" ")
      end

      return "Released by #{release.by}. The app sent them to the shop, but has not seen them there since. Press #{PlainWords::READ_SHOP}." if release.unseen?

      "Released by #{release.by}. A push from this page adds them, once you have seen the whole text of its dry run."
    end

    def line_language(code) = PreparedVersionLine::LANGUAGES.fetch(code.to_s) { code.to_s == "en" ? "English" : code.to_s }

    # What a step of a push adds to the shop's descriptions (#117), as
    # [["German", ["A: …", "B: …"], the whole text as a reader sees it], …];
    # empty for every other step.
    def released_texts(step)
      return [] unless [ Shopify::ReleasedLines::STEP, Shopify::ReleasedLines::TRANSLATIONS_STEP ].include?(step["name"])

      texts = Shopify::ReleasedLines.texts_of(ShopPush.new(steps: [ step ]))
      texts.map { |code, text| [ line_language(code), Imports::DescriptionHtml.version_texts(step.dig("about", "added", code).to_a), Shopify::ReleasedLines.visible(text).join("\n") ] }
    end

    # The photos a line was read from, by their numbers in the gallery now:
    # the row keeps their hashes, since another picture may come before them.
    def line_photos(row)
      hashes = Array(row.details["photos"])
      numbers = row.prepared_product.images.select { |image| image.approved? && hashes.include?(image.sha256) }.uniq(&:sha256).map { |image| "##{image.position + 1}" }
      return "photos that are not approved any more" if numbers.empty?

      "#{'photo'.pluralize(numbers.size)} #{numbers.to_sentence}"
    end

    # The same of a line in another language (docs/IMPORT.md, "The languages
    # of a line"). row: as above, or nil.
    def line_translation_source(row, language)
      return "Written by a person for another English line than there is now: it is kept and not sent." if row&.translation_outdated?(language)

      written = row&.translation(language).present?
      return written ? "Written by a person." : "Left empty by a person: as in English." if row&.locked?(PreparedVersionLine.field_of(language))

      written ? "Translated with the description." : "Empty: as shown in grey."
    end

    # ------------------------------------------------------ the main action

    # The one action beside the title (docs/design/README.md, "The main
    # action"): what is open first, then the shop. A write to the shop is
    # offered only where the section "Shop" offers it: "Push & activate"
    # (#97, Shopify::Overview#chain_offered?) as the button of that
    # section's form, shown a second time; else a write step by step as the
    # link to its confirmation page (Shopify::Overview#pushable?); otherwise
    # where the first blocker of the latest push is settled (#97), else the
    # matching dry run. nil where there is none.
    def main_action(product, prepared, steps, shop)
      return prepare_product(product) unless prepared
      return Action.new(label: "being prepared\u2026", kind: :badge) if prepared.run_pending?
      # A product taken in for its stock alone is released on purpose or not at all: "More" has the button and says what follows.
      return nil if prepared.joined? || prepared.stock_only?
      return Action.new(label: "Release", path: hold_admin_product_preparation_path(product, state: "release"), method: :patch) if prepared.held?

      if steps.any?(&:failed?)
        return Action.new(label: "Retry failed steps", path: run_admin_product_preparation_path(product, retry: "failed"))
      end
      return review_action(product, prepared) if prepared.review?
      return prepare_again(product) if prepared.new? || prepared.waiting?
      return nil unless prepared.ready?

      shop_action(product, shop)
    end

    # Where a blocker of a push is settled (#97): a link to the section of
    # the page or to the supplier's listing, or one of the page's own
    # buttons; nil where it is settled in the shop or by reading it again.
    def blocker_action(product, problem)
      code = problem["code"].to_s
      if (section = BLOCKER_SECTIONS[code])
        return Action.new(label: BLOCKER_WORDS.fetch(code), path: "##{section}", method: :get, kind: :link)
      end

      case code
      when "draft_differs", "not_a_draft" then Action.new(label: "See what differs", path: "#latest-push", method: :get, kind: :link)
      when "stock_undecided" then Action.new(label: "Open the supplier\u2019s listing", path: admin_product_path(product, anchor: "reading"), method: :get, kind: :link)
      when "preparation_due" then prepare_again(product)
      end
    end

    # ------------------------------------------------------ the open points

    # What the tab "Prepared data" lists as found: the exclusions, what a
    # person has to settle, what a model found, the steps that failed, and
    # apart from them what a person accepted and the notes.
    def open_points(prepared, steps)
      open = prepared.open_review_reasons
      findings, to_settle = open.partition { |entry| AI_CODES.include?(entry["code"].to_s) }
      points = ->(entries) { PlainWords::Reasons.call(entries, prepared: prepared).map { |finding| point(prepared, finding) } }
      OpenPoints.new(
        excluded: points.call(prepared.exclusion_reasons), to_settle: points.call(to_settle), findings: points.call(findings), errors: steps.select(&:failed?),
        accepted: points.call(prepared.review_reasons.select { |entry| entry["acknowledged"] }), notes: points.call(prepared.notes)
      )
    end

    # Main or side (#121), as Imports::Standing reads it: what the product
    # counts as now, whose word that is, and what a person can do about it.
    def standing_line(prepared)
      reading = Imports::Standing.of(prepared)
      name = prepared.franchise&.name
      case reading.basis
      when "product" then "Counts as a #{reading.value} product: set for this product alone, whatever its franchise is."
      when "franchise" then "Counts as a #{reading.value} product, as its franchise “#{name}”."
      when "not_sorted"
        safe_join([ "Counts as a side product: nobody sorted its franchise “#{name}” into main or side yet. ",
                    link_to("Sort it on the page “Franchises”", admin_franchises_path(anchor: "sorting"), class: "underline"), ", or set this product apart here." ])
      else "Counts as a side product: it has no franchise. Choose its franchise above, or set this product apart here."
      end
    end

    # Why the scheduled run does not create this side product, in a
    # sentence that ends in what to do, or nil
    # (Imports::Automation::DraftCheck#turn, from the database alone). That
    # it waits for its turn is said only in a stage that creates drafts, and
    # only where nothing else holds the product. That it waited out its 14
    # days is said in every stage: from then on it is a person's, whatever
    # the run does and whatever its franchise is sorted as later.
    def turn_line(prepared)
      Imports::Automation::DraftCheck.new.turn(prepared, walk: FeedSettings.import_automation_creates_drafts?)&.detail
    end

    # The choices of the product's own "Main or side": as its franchise
    # (what that is now), or set apart.
    def standing_choices(prepared)
      follows = Imports::Standing.follows(prepared.franchise)
      [ [ "As its franchise (#{follows.value} now)", "" ], [ "Main product", Imports::Standing::MAIN ], [ "Side product", Imports::Standing::SIDE ] ]
    end

    # A product link (owner, decision AC): the tab "Prepared data" where the
    # listing has a prepared product, else "Supplier data".
    def product_page_path(product, prepared)
      prepared ? admin_product_preparation_path(product) : admin_product_path(product)
    end

    private

    # A letter needs its line; what an "Exclusive" adds may stay unsaid
    # (Imports::VersionLines#extra).
    def nothing_says(label)
      if label == Imports::VersionLines::EXCLUSIVE
        return "The supplier's words name no thing code is sure of for the extra “Exclusive” stands for: the description gets no line for it. Write the line."
      end

      "Nothing says it: neither the supplier's option values nor a labelled line of its description. Write the line."
    end

    # An anchor of the tab "Prepared data": on that tab the anchor alone,
    # from the other two the tab with it; without an anchor the tab itself.
    def page_anchor(head, tab, anchor)
      return admin_product_preparation_path(head.product) unless anchor

      "#{admin_product_preparation_path(head.product) unless tab == :prepared}##{anchor}"
    end

    def prepare_product(product)
      return nil unless product.published?

      Action.new(label: "Prepare product", path: admin_product_preparation_path(product))
    end

    def prepare_again(product, primary: true)
      Action.new(label: "Prepare again", path: run_admin_product_preparation_path(product), primary: primary,
                 title: "Prepares what changed since the last time. What is done already is not repeated.")
    end

    # Beside "Finish review", where it accepts more than one doubt at once:
    # how many, and that one of them is the same statue twice, perhaps. The
    # button does what it did.
    def finishing_note(prepared)
      return nil unless prepared&.review? && !prepared.held?

      codes = prepared.open_review_reasons.map { |entry| entry["code"].to_s }.uniq
      doubts = codes & SETTLED_BY_FINISHING
      return nil if doubts.size < 2

      [
        "\"Finish review\" accepts #{doubts.size} open points at once.",
        ("One of them: this may be the same statue as another product." if doubts.include?("possible_duplicate")),
        ("What is missing stays open." if (codes - doubts).any?)
      ].compact.join(" ")
    end

    def review_action(product, prepared)
      gap = prepared.open_review_reasons.find { |entry| !SETTLED_BY_FINISHING.include?(entry["code"].to_s) }
      unless gap
        return Action.new(label: "Finish review", path: review_admin_product_preparation_path(product), method: :patch, title: FINISHING)
      end

      code = gap["code"].to_s
      words = REASON_ACTIONS.fetch(code, "See what is open")
      Action.new(label: words, path: "##{REASON_SECTIONS.fetch(code, 'open-points')}", method: :get, kind: :link)
    end

    def shop_action(product, shop)
      return prepare_again(product, primary: false) unless shop.configured?
      if (step = shop.chain_step)
        return Action.new(label: "Push & activate: step #{step.first} of 4\u2026", kind: :badge)
      end
      return Action.new(label: "the shop is being read or written\u2026", kind: :badge) if shop.busy?
      return Action.new(label: shop.chain.label(shop.domain), path: CHAIN_FORM, kind: :confirm) if shop.chain_offered?

      # Not for a draft where the sentence of "Push & activate" sends a person
      # to a dry run first (what the shop did not keep, a stock that is not
      # there): the write of the latest dry run stays under "Step by step".
      # A stock dry run's write is what such a sentence leads to.
      first = shop.chain_next && shop.link&.created? && !shop.preview&.maintenance?
      if shop.pushable? && !first
        preview = shop.preview
        label = if preview.activation? then "Activate the draft\u2026" elsif preview.maintenance? then "Write the stock and prices\u2026" else "Push into the shop\u2026" end
        return Action.new(label: label, path: push_admin_product_shop_path(product, preview: preview.id), method: :get, kind: :link)
      end

      # Something in the way of the latest push, which still shows the
      # product as it is: where the first of it is settled (#97).
      settle = shop.in_the_way.filter_map { |problem| blocker_action(product, problem) }.first
      return settle if settle

      disabled = shop.busy? || !shop.configured?
      # Where "Push & activate" sends a person to the button "Read the shop
      # (dry run)" (after a write that failed or has no known outcome, a run
      # that ended before it sent anything, an image the shop gave up on),
      # the main action is that dry run under that name, and so it is for
      # a draft that lacks something; where it says the stock comes first,
      # the dry run of the stock is; where it says the draft is checked
      # again, that dry run is, as for every draft below (#97).
      if shop.chain_next == :read || (shop.link && shop.in_the_way.any? { |problem| problem["code"] == "draft_incomplete" })
        return Action.new(label: "Read the shop (dry run)", path: preview_admin_product_shop_path(product), disabled: disabled,
                          title: "Asks the shop what it has for this product and works out what a push would send. Nothing is written to the shop.")
      end
      if shop.link && shop.chain_next == :stock
        return Action.new(label: "Check stock and prices", path: preview_admin_product_shop_path(product, maintain: 1), disabled: disabled,
                          title: "Reads the shop's stock and prices of each variant and says what keeping the stock and prices would write. Nothing is written to the shop.")
      end

      if shop.link.nil?
        Action.new(label: "Run dry run", path: preview_admin_product_shop_path(product), disabled: disabled,
                   title: "Asks the shop what it has for this product and works out what a push would send, after reading the supplier's listing again " \
                          "where it is too old for the starting stock. Nothing is written to the shop.")
      elsif shop.activation_offered?
        Action.new(label: "Check draft for activation", path: preview_admin_product_shop_path(product, activate: 1), disabled: disabled,
                   title: "Reads the draft the import created and says whether it is what the plan says. Nothing is written.")
      else
        Action.new(label: "Check stock and prices", path: preview_admin_product_shop_path(product, maintain: 1), disabled: disabled,
                   title: "Reads the shop's stock and prices of each variant, and the supplier's listing where a refill is due, and says what keeping the " \
                          "stock and prices would write. Nothing is written to the shop.")
      end
    end

    def point(prepared, finding)
      code = finding.code
      lines = code == "model_concerns" ? finding.details.flat_map { |detail| detail.split(" | ").map(&:strip) }.reject(&:empty?) : []
      anchor = REASON_SECTIONS[code]
      # A franchise is confirmed in its row of the page "Franchises", not in the field.
      path = if code == "franchise_unconfirmed" && prepared.franchise then admin_franchises_path(anchor: "franchise-#{prepared.franchise.id}")
      elsif anchor then "##{anchor}"
      end
      Point.new(code: code, words: finding.label, sayings: PlainWords.by_todo(finding.sentences), lines: lines, path: path, action: REASON_ACTIONS[code],
                accepted_by: finding.entries.first["acknowledged_by"], steps: finding.steps, details: finding.details)
    end
  end
end
