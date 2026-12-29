module Admin
  # The "Prepared data" tab of a product: what the shop will offer, what a
  # person has to decide, and the decisions themselves. Everything a person
  # changes goes through Imports::Decisions; a run is queued, never executed
  # inside the request.
  class PreparationsController < BaseController
    TEXT_PARTS = Imports::CorrectionForm::COPY_PARTS.map(&:to_sym).freeze
    PRODUCT_FIELDS = [
      *Imports::CorrectionForm::TEXT.map(&:to_sym), :franchise_id, :release_date, :edition_size,
      {
        dimensions: Imports::CorrectionForm::SIDES.map(&:to_sym), packed_size: Imports::CorrectionForm::SIDES.map(&:to_sym), copy: TEXT_PARTS,
        translations: Ai::Prompts::Translation::LANGUAGES.keys.to_h { |language| [ language.to_sym, TEXT_PARTS ] }
      }
    ].freeze
    VARIANT_FIELDS = [ *Imports::CorrectionForm::VARIANT_TEXT.map(&:to_sym), :scale, :price_eur, :manual_shipping_cost_eur ].freeze
    READING_SHOP = "The app is now looking at the shop. Nothing there will change.".freeze

    before_action :set_product
    before_action :set_prepared, except: :create
    before_action :require_prepared, except: %i[show create]

    rescue_from Imports::Busy, Imports::Error, ActiveRecord::RecordInvalid do |error|
      message = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages.to_sentence : error.message
      # A refused image decision or place returns to the images, a refused line to the lines.
      anchor = { "image" => "images", "place_image" => "images", "version_lines" => "version-lines", "unlock_version_line" => "version-lines",
                 "release_version_lines" => "version-lines", "withdraw_version_lines" => "version-lines", "ask_version_photos" => "version-lines" }[action_name]
      redirect_to admin_product_preparation_path(@product, anchor: anchor), alert: message
    end

    def show
      return @head = ProductHead.new(@product, prepared: nil) unless @prepared

      @steps = @prepared.steps.to_a
      # Through the association, so that the sentences about the variants (PlainWords) read them once.
      ActiveRecord::Associations::Preloader.new(records: [ @prepared ], associations: { variants: :supplier_variant }).call
      @variants = @prepared.variants.to_a
      # What the supplier's page states about shipping, beside the shipping cost a person enters.
      @shipping_stated = Array(@prepared.supplier_product&.source_values&.dig("shipping_costs"))
      # The labels the description explains (#117): the letters the active variants hold, and their set.
      @version_labels = Imports::VersionLines.labels(@variants.select(&:active?).map(&:edition))
      # Until the step wrote them, a letter without a line is not one nothing explains.
      @version_lines_written = Imports::Steps::ExplainVersions.written?(@steps.detect { |step| step.name == "version_lines" })
      # Through the association, so that the shop's order is read by its
      # one reader (PreparedProduct#shop_images, #80).
      ActiveRecord::Associations::Preloader.new(records: [ @prepared ], associations: { images: :product_image }).call
      @images = @prepared.images.to_a
      @franchises = Franchise.order(Arel.sql("lower(name)")).to_a
      @ai_blocker = Imports::Pipeline.ai_blocker
      # The shop's editions, colours and scales the variants' fields offer (#73).
      @shop_values = Imports::ShopValues.new
      @shop = Shopify::Overview.new(@prepared)
      # Open proposals of a successor listing on either side, the joins the
      # product of the shop rests on, and proposals that lapsed with a reason
      # (#71; docs/IMPORT.md, "A successor listing"). A row that lapsed
      # before has none and is not shown.
      @successors = SuccessorCandidate.of(@prepared).where("status IN ('open', 'joined') OR (status = 'lapsed' AND lapse_reason IS NOT NULL)").includes(
        prepared_product: [ :shop_product, { images: :product_image }, { primary_source: :product } ],
        successor: [ { images: :product_image }, { primary_source: :product } ]
      ).order(:id).to_a
      # The head of the page (#77, PR 4): what every tab shows, from what this tab loaded, and the
      # shop's line in the words of Shop import's row, from the same readers.
      @head = ProductHead.new(@product, prepared: @prepared, steps: @steps, images: @images)
      ids = [ @prepared.id ]
      @shop_entry = ShopLinks.for_prepared(ids).fetch(@prepared.id)
      @shop_outlook = ShopOutlook.new.for([ @shop_entry ])[@prepared.id]
      @shop_open = ShopLinks.open_among(ids).include?(@prepared.id)
      @shop_verdict = ShopLinks.dry_run_verdicts(ids)[@prepared.id]
    end

    # Takes the listing in and prepares it for the first time.
    def create
      prepared = Imports::Intake.call(@product)
      queue(prepared)
      redirect_to admin_product_preparation_path(@product), notice: "Preparing the product…"
    end

    def update
      form = Imports::CorrectionForm.for_product(@prepared, params.fetch(:prepared, {}).permit(*PRODUCT_FIELDS).to_h)
      return redirect_to(admin_product_preparation_path(@product), alert: form.errors.join(" ")) unless form.valid?

      attributes = with_new_franchise(form.attributes)
      corrected(decisions.correct(attributes), attributes.keys)
    end

    def variant
      variant = @prepared.variants.find(params[:variant_id])
      form = Imports::CorrectionForm.for_variant(variant, params.fetch(:variant, {}).permit(*VARIANT_FIELDS).to_h)
      return redirect_to(admin_product_preparation_path(@product), alert: form.errors.join(" ")) unless form.valid?

      corrected(decisions.correct_variant(variant, form.attributes), form.attributes.keys)
    end

    def unlock
      variant = @prepared.variants.find(params[:variant_id]) if params[:variant_id].present?
      record = variant || @prepared
      field = text_param(:field)
      return redirect_to(admin_product_preparation_path(@product), alert: "Unknown field.") unless record.class::PREPARED_FIELDS.include?(field)

      decisions.unlock(field, variant: variant)
      queue(@prepared)
      # Nothing but a person fills the shipping cost: handed back, it is gone.
      notice = field == "manual_shipping_cost_eur" ? "The shipping cost you entered no longer counts, from the next preparation on." : "The app fills in \"#{Imports::CorrectionForm.name_of(field)}\" by itself again."
      redirect_to admin_product_preparation_path(@product), notice: notice
    end

    def image
      image = @prepared.images.find(params[:image_id])
      decision = { "approve" => "approved", "exclude" => "excluded", "undo" => nil }.fetch(params[:decision].to_s) { return head(:unprocessable_content) }
      placed = places
      decisions.decide_image(image, decision)
      # An image that gave up its place in the shop's order: the step
      # chooses again among the photos that are left.
      freed = places != placed
      queue(@prepared) if freed
      notice = "Image #{image.position + 1}: #{decision ? decision : 'decision taken back'}.#{' Its place in the shop is chosen again…' if freed && !@prepared.held?}"
      redirect_to admin_product_preparation_path(@product, anchor: "images"), notice: notice
    end

    # The first or the second image of a new product in the shop (#80): a
    # person's place, locked; the step chooses the other around it.
    def place_image
      image = @prepared.images.find(params[:image_id])
      place = text_param(:place).to_s
      return head(:unprocessable_content) unless Imports::Decisions::PLACES.key?(place)
      return redirect_to(admin_product_preparation_path(@product, anchor: "images"), notice: "Nothing was changed.") unless decisions.place_image(image, place)

      queue(@prepared)
      named = place == "first" ? "first in the shop" : "second in the shop, shown on hover"
      redirect_to admin_product_preparation_path(@product, anchor: "images"), notice: "Image #{image.position + 1}: #{named}, locked.#{' Preparing again…' unless @prepared.held?}"
    end

    # What the letters of the variants stand for in the description (#117;
    # docs/IMPORT.md, "What the letters stand for"): a person's line, each
    # locked alone, apart from the description's own lock.
    def version_lines
      labels = Imports::VersionLines.labels(@prepared.active_variants.map(&:edition))
      texts, shown = %i[version_lines version_lines_shown].map { |name| params[name].respond_to?(:permit) ? params[name].permit(*labels).to_h : {} }
      # The form reads a mark only for a label a variant holds.
      keep = Array(params[:version_lines_keep]).grep(String)
      translations, translations_shown = %i[version_line_translations version_line_translations_shown].map { |name| line_translations(name, labels) }
      form = Imports::CorrectionForm.for_version_lines(@prepared, texts, shown: shown, keep: keep, translations: translations, translations_shown: translations_shown)
      return redirect_to(lines_path, alert: form.errors.join(" ")) unless form.valid?
      changed = form.attributes.keys + form.translations.flat_map { |language, own| own.keys.map { |label| "#{label} (#{PreparedVersionLine::LANGUAGES.fetch(language)})" } }
      saved = changed.any? && decisions.correct_version_lines(form.attributes, form.translations, form.translated_lines)
      return refuse_lines(form, changed) if form.refused.any?
      return redirect_to(lines_path, notice: "Nothing was changed.") unless saved

      queue(@prepared)
      redirect_to lines_path, notice: "Saved and locked: #{'line'.pluralize(changed.size)} #{changed.to_sentence}.#{' Preparing again…' unless @prepared.held?}"
    end

    # Hands a line back, or its text in one other language: the preparation writes it again.
    def unlock_version_line
      label = text_param(:label).to_s
      language = text_param(:language)
      return redirect_to(lines_path, notice: "Nothing was changed.") unless decisions.unlock_version_line(label, language: language)

      queue(@prepared)
      named = language ? " (#{PreparedVersionLine::LANGUAGES.fetch(language)})" : ""
      redirect_to lines_path, notice: "Line #{label.truncate(PreparedVersionLine::LABEL_LIMIT)}#{named} is written by the app again."
    end

    # The lines of a product the shop has, as the page showed them, released
    # for the description there (docs/IMPORT.md, "Products the shop has").
    # The shop is read next, by queries, so that the page shows the whole
    # text; only the confirmed push writes it.
    def release_version_lines
      return redirect_to(lines_path, notice: "Nothing was changed.") unless decisions.release_version_lines(shown: text_param(:shown))

      reading = read_shop
      redirect_to lines_path, notice: "The lines are released. #{reading ? READING_SHOP : 'Nothing was sent: press "Read the shop (dry run)" to see the whole text, then push it.'}"
    end

    def withdraw_version_lines
      changed = decisions.withdraw_version_lines
      redirect_to lines_path, notice: changed ? "The release is taken back. Nothing in the shop was changed." : "Nothing was changed."
    end

    # One paid question to a model about the photos of this product, asked in the job.
    def ask_version_photos
      blocker = Imports::Pipeline.ai_blocker
      return redirect_to(lines_path, alert: "Model work is not switched on, so the photos cannot be asked.") if blocker
      return redirect_to(lines_path, notice: "The photos are being asked already.") unless decisions.ask_version_photos

      queue(@prepared)
      redirect_to lines_path, notice: "Asking the photos…"
    end

    def run
      return redirect_to(admin_product_preparation_path(@product), alert: "The product is on hold. Release it first.") if @prepared.held?

      steps = Imports::Pipeline::STEP_NAMES & Array(params[:steps]).map(&:to_s)
      steps |= @prepared.steps.select(&:failed?).map(&:name) if params[:retry] == "failed"
      queue(@prepared, force: steps)
      redirect_to admin_product_preparation_path(@product), notice: steps.any? ? "Running again: #{steps.map { |step| PlainWords.step(step) }.to_sentence}…" : "Preparing the product…"
    end

    # Reads the shop's references again, in a job: queries only, with a
    # client built to read (ShopReferencesJob). The product is prepared
    # afterwards, so that the steps whose input changed run.
    def read_references
      unless FeedSettings.shopify_configured?
        return redirect_to(admin_product_preparation_path(@product), alert: "The app is not connected to the shop yet (docs/SHOPIFY.md), so it cannot read the shop's entries.")
      end

      held = @prepared.held?
      @prepared.update_columns(run_requested_at: Time.current) unless held
      ShopReferencesJob.perform_later(held ? nil : @prepared.id, by: current_admin.email)
      redirect_to admin_product_preparation_path(@product),
                  notice: "Reading the shop's entries again… Nothing is written to the shop.#{' The product is prepared again afterwards.' unless held}"
    end

    def hold
      case params[:state]
      when "pause" then decisions.pause(text_param(:note))
      when "exclude" then decisions.exclude(text_param(:note))
      when "release" then decisions.release
      else return head(:unprocessable_content)
      end
      notices = { "pause" => "Paused. Nothing happens to this product until you press \"Release\".", "exclude" => "Excluded from the import.", "release" => "Released." }
      reading = READING_SHOP if params[:state] == "release" && read_shop
      redirect_to admin_product_preparation_path(@product), notice: [ notices.fetch(params[:state]), reading ].compact.join(" ")
    end

    # Main or side for this product alone, or as its franchise again
    # (#121). Nothing is run for it and nothing is sent.
    def standing
      changed = decisions.set_standing(text_param(:standing))
      return redirect_to(admin_product_preparation_path(@product, anchor: "field-franchise"), notice: "Nothing was changed.") unless changed

      reading = Imports::Standing.of(@prepared.reload)
      said = @prepared.standing ? "This product now counts as a #{reading.value} product, whatever its franchise is." : "This product follows its franchise again: it counts as a #{reading.value} product."
      redirect_to admin_product_preparation_path(@product, anchor: "field-franchise"), notice: "#{said} If you want to push it, read the shop again first."
    end

    def review
      if params[:state] == "flag"
        decisions.flag(text_param(:note))
        return redirect_to(admin_product_preparation_path(@product), notice: "Flagged for review.")
      end

      decisions.finish_review
      open = @prepared.reload.open_review_reasons
      if open.any?
        redirect_to admin_product_preparation_path(@product), alert: "Still open: #{open.map { |entry| PlainWords::Reasons.label(entry['code']) }.uniq.join(', ')}. These cannot be accepted. See \"What was found\" for what to do."
      else
        redirect_to admin_product_preparation_path(@product), notice: [ "Review finished.", (READING_SHOP if read_shop) ].compact.join(" ")
      end
    end

    # The new listing is the same statue: it becomes the listing the product
    # of the shop reads (Imports::Decisions#join_successor). Of a product
    # taken in for its stock (#170) the form names the pair of each variant,
    # and nothing is prepared afterwards.
    def join_successor
      candidate = successor_candidate
      product = candidate.prepared_product
      Imports::Decisions.new(product, by: current_admin.email).join_successor(candidate, choices: numbered_param(:pairs))
      queue(product.reload)
      redirect_to admin_product_preparation_path(@product),
                  notice: "Joined. #{joined_words(product)}"
    end

    # Another statue: the new listing is prepared as a product of its own, and
    # the pair is not proposed again.
    def refuse_successor
      candidate = successor_candidate
      Imports::Decisions.new(candidate.prepared_product, by: current_admin.email).refuse_successor(candidate)
      queue(candidate.successor.reload)
      redirect_to admin_product_preparation_path(@product), notice: "Not joined. The new listing becomes a product of its own."
    end

    # Puts both products back as they were before the join.
    def undo_join
      candidate = successor_candidate
      Imports::Decisions.new(candidate.prepared_product, by: current_admin.email).undo_join(candidate)
      [ candidate.prepared_product, candidate.successor ].each { |prepared| queue(prepared.reload) }
      redirect_to admin_product_preparation_path(@product),
                  notice: "Undone. The product of the shop follows its old listing again, and the new listing is a product of its own."
    end

    private

    # A line in another language written beside an English line that is
    # another by now (a run, another tab): it is not saved, and the page,
    # as things stand now, has the person's words in its field. The other
    # lines are saved; the run waits for the next save, since it would load
    # the page again under those words.
    def refuse_lines(form, saved)
      refused = form.refused.flat_map { |language, own| own.keys.map { |label| "#{label} (#{PreparedVersionLine::LANGUAGES.fetch(language)})" } }
      @refused_lines = form.refused
      show
      flash.now[:alert] = "Not saved: #{'line'.pluralize(refused.size)} #{refused.to_sentence}. The English line changed after you opened the page. " \
                          "Your words are still in the field. Compare them with the new English line, then save again."
      flash.now[:notice] = "Saved and locked: #{'line'.pluralize(saved.size)} #{saved.to_sentence}. The product is prepared again with the next save." if saved.any?
      render :show, status: :unprocessable_content
    end

    # What follows the new listing now: of a product taken in for its stock, the stock only once it was taken over.
    def joined_words(product)
      return "The product of the shop now follows the new listing and is prepared again." unless product.stock_only?
      return "The stock of the shop's product now follows the new listing." if product.shop_product.stock_kept?

      "The product of the shop now follows the new listing. Its stock is still the shop's: take it over on the product's page."
    end

    # Only a proposal the page's prepared product is a side of.
    def successor_candidate = SuccessorCandidate.of(@prepared).find(params[:candidate_id])

    def set_product
      @product = Product.includes(:supplier).find(params[:product_id])
    end

    def set_prepared
      @prepared = Imports::Intake.linked(@product)
    end

    def require_prepared
      redirect_to admin_product_preparation_path(@product), alert: "This product has not been prepared yet." unless @prepared
    end

    def decisions = Imports::Decisions.new(@prepared, by: current_admin.email)

    # The shop is read for the product without a further click, where the
    # POST left it ready (#97): a dry run in a job, queries only. The
    # request, or nil where none was queued (Shopify::AutoPreview).
    def read_shop = Shopify::AutoPreview.request(@prepared.reload, by: current_admin.email)

    # The fields of the lines in the other languages, { language => { label => text } }.
    def line_translations(name, labels)
      return {} unless params[name].respond_to?(:permit)

      params[name].permit(PreparedVersionLine::LANGUAGES.keys.to_h { |language| [ language.to_sym, labels ] }).to_h
    end

    def lines_path = admin_product_preparation_path(@product, anchor: "version-lines")
    def places = Imports::Decisions::PLACES.values.map { |name| @prepared.public_send(name) }

    # A franchise typed into the form is one the person vouches for.
    def with_new_franchise(attributes)
      name = params.dig(:prepared, :new_franchise).to_s.squish.presence or return attributes

      franchise = Franchises::Directory.new.register(name: name.truncate(120, omission: ""), origin: "manual", status: "confirmed")
      franchise.id == @prepared.franchise_id ? attributes.except("franchise_id") : attributes.merge("franchise_id" => franchise.id)
    end

    # What depends on a corrected field is built again by the steps.
    def corrected(changed, fields)
      return redirect_to(admin_product_preparation_path(@product), notice: "Nothing was changed.") unless changed && fields.any?

      queue(@prepared)
      named = (fields.map(&:to_s) - Imports::Decisions::COMPANIONS.values).map { |field| Imports::CorrectionForm.name_of(field) }
      redirect_to admin_product_preparation_path(@product), notice: "Saved and locked: #{named.join(', ')}.#{' Preparing again…' unless @prepared.held?}"
    end

    def queue(prepared, force: [])
      return if prepared.held?

      prepared.update_columns(run_requested_at: Time.current)
      ProductPreparationJob.perform_later(prepared.id, force: force, by: current_admin.email)
    end
  end
end
