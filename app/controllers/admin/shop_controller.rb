module Admin
  # The "Shop" section of a prepared product (docs/SHOPIFY.md, "In the admin
  # interface"): which product of the shop it is, what the shop was found to
  # have, a dry run of the push, and the decisions about what was found.
  #
  # No request of this controller contacts the shop. A reading is a job
  # (ShopPreviewJob) and the page shows what it recorded. A decision is
  # offered on a product the latest reading found and on nothing else: no ID
  # of the shop is typed in. Every decision goes through Imports::Decisions,
  # and what follows from it for the SKUs is a queued run.
  #
  # A dry run is one of a push, (activate) one of activating the draft the
  # import created, or (maintain) one of keeping the stock and, for a
  # product the import created, its price, cost and warehouse location (of one
  # whose stock a person took over, "Released in China"), and the discounts a
  # person entered, which lower a price (also of a product the shop had): the kinds are never mixed, and a write is of the kind its
  # dry run was.
  #
  # The stock's decisions (purchases, taking the stock of a product the shop
  # had over) and the discounts go through Imports::Decisions like every
  # other. A closed or gone listing needs no word: the stock rule gives the
  # owner's own units, otherwise 0 (owner, 2026-12-11, confirmed 2026-12-13).
  #
  # A write rests on the dry run a person looked at: it is confirmed on a
  # page of its own (GET push), which names the product, the shop and what
  # the dry run would send, with the button of that page (owner, 2026-12-09:
  # nothing is typed). The confirming POST carries the dry run and the domain
  # the page named; both are checked, and the write is a job (ShopPushJob)
  # that checks everything again before it sends anything.
  #
  # "Push & activate" (#97) is confirmed by its own button on the product's
  # page, which names the shop: one POST for the dry run, the push and the
  # activation, which the job makes one after another, each resting on the
  # one before (Shopify::PushAndActivate).
  class ShopController < BaseController
    NOT_FOUND = "The last dry run did not find that product in the shop. Press \"Read the shop (dry run)\" again.".freeze
    NOT_CONFIGURED = "The app is not connected to the shop yet (docs/SHOPIFY.md).".freeze
    NOT_RELEASED = "Pushes from this page are switched off. An owner switches them on under \"Settings\" (SHOPIFY_ADMIN_PUSH_ENABLED). A dry run works all the same.".freeze
    BUSY = "The app is already reading or writing the shop for this product. Wait until that is done.".freeze
    NOT_OURS = "The shop had this product before the app, so it cannot be activated from here. Change its status in Shopify.".freeze
    NOT_LINKED = "This product is not in the shop yet, so there is no stock to check.".freeze
    ONE_KIND = "Press only one of the dry runs at a time.".freeze
    OTHER_VARIANT = "That variant does not belong to this product. Load the page again.".freeze

    before_action :set_product
    before_action :set_prepared

    rescue_from Imports::Busy, Imports::Error, ActiveRecord::RecordInvalid do |error|
      message = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages.to_sentence : error.message
      back alert: message
    end

    # Reads the shop for the product, in a job: a dry run of the push, with
    # activate=1 one of activating its draft, with maintain=1 one of keeping
    # its stock.
    def preview
      activate = text_param(:activate) == "1"
      maintain = text_param(:maintain) == "1"
      return back(alert: NOT_CONFIGURED) unless FeedSettings.shopify_configured?
      return back(alert: BUSY) if Shopify::Overview.new(@prepared).busy?
      return back(alert: ONE_KIND) if activate && maintain
      return back(alert: NOT_OURS) if activate && !@prepared.shop_product&.created?
      return back(alert: NOT_LINKED) if maintain && !@prepared.shop_product

      request = @prepared.shop_push_requests.create!(dry_run: true, activate: activate, maintain: maintain, requested_by: current_admin.email, created_at: Time.current)
      ShopPreviewJob.perform_later(request.id)
      reading = if activate then "Reading the shop to see whether the draft can be activated…"
      elsif maintain then "Reading the shop's stock and prices…"
      elsif @prepared.shop_product then "Reading the shop…"
      else "Reading the shop, and the supplier's listing if needed…"
      end
      back notice: "#{reading} This is a dry run: nothing is written."
    end

    # The page that confirms a write. It shows, and changes nothing.
    def confirm
      @preview = @prepared.shop_pushes.find_by(id: text_param(:preview), dry_run: true)
      @refusal = push_refusal(@preview)
      @domain = FeedSettings.shopify_shop_domain
    end

    # The confirmed write, queued. One dry run is confirmed once.
    def push
      preview = @prepared.shop_pushes.find_by(id: text_param(:preview_id), dry_run: true)
      refusal = push_refusal(preview) and return back(alert: "Not pushed. #{refusal}")
      domain = FeedSettings.shopify_shop_domain
      unless text_param(:shop) == domain
        return redirect_to push_admin_product_shop_path(@product, preview: preview.id), alert: "Nothing was sent. The app is connected to another shop now (#{domain}). Check this page again."
      end

      queue_write(confirms: preview, shop_domain: domain)
      writing = if preview.activation? then "Activating the draft in"
      elsif preview.maintenance? then "Writing the stock and prices to"
      else "Pushing the product into"
      end
      back notice: "#{writing} #{domain}… This page shows the result when it is done."
    rescue ActiveRecord::RecordNotUnique
      back alert: "Nothing was sent again. This dry run was used already. Read the shop again for a new one."
    end

    # "Push & activate" (#97): the dry run, the push and the activation of
    # this product, confirmed by the button of the product's page, which
    # names the shop and carries the product's latest push as the page
    # showed it and the digest of its plan. All of it is checked here and
    # again by the job (Shopify::PushAndActivate). One push shown, one click.
    def push_and_activate
      offer = Shopify::PushAndActivate.offer(@prepared)
      refusal = chain_refusal(offer) and return back(alert: "Not started. #{refusal}")
      domain = FeedSettings.shopify_shop_domain
      return back(alert: "Not started. The app is connected to another shop now (#{domain}). Check this page again.") unless text_param(:shop) == domain

      queue_write(confirms: offer.basis, shop_domain: domain, combined: true, plan_digest: offer.digest)
      back notice: "#{offer.label(domain)}… This page shows how far it is, and the result."
    rescue ActiveRecord::RecordNotUnique
      # Two clicks at once: the table took one (the unique index on confirms_id).
      back alert: "It is running already from the first click. This page shows how far it is."
    end

    # This product is the shop's product the person chose.
    def link
      match = recorded_match or return back(alert: NOT_FOUND)

      changed = Shopify::ProductLinks.link_match(@prepared, match, by: current_admin.email)
      return back(notice: "This was the linked product already.") unless changed

      back notice: "Linked to #{match.product_id} \"#{match.title}\". #{read_again ? 'The app reads the shop again to see what is missing there.' : 'Read the shop again to see what is missing there.'}"
    end

    def unlink
      changed = decisions.unlink_shop_product
      back notice: changed ? "The link was removed." : "There was no link."
    end

    # The shop's product the person chose is another statue than this one.
    def other_statue
      match = recorded_match or return back(alert: NOT_FOUND)

      changed = Shopify::ProductLinks.declare_other_statue(@prepared, match, by: current_admin.email)
      return back(notice: "That was said already.") unless changed

      if match.skus.any?
        queue_run
        back notice: "\"#{match.title}\" is another statue. It has the SKU #{match.skus.join(', ')}, so this product is prepared again and gets its own SKU."
      elsif match.titled?
        queue_run
        back notice: "\"#{match.title}\" is another statue. It has the same title, so this product is prepared again and gets a number."
      else
        back notice: "\"#{match.title}\" is another statue and no longer in the way. #{read_again ? 'The shop is being read again.' : 'Read the shop again.'}"
      end
    end

    def withdraw_other_statue
      id = ShopProduct.gid(text_param(:shop_product))
      changed = decisions.withdraw_other_statue(id)
      return back(notice: "Nothing was changed.") unless changed

      queue_run
      back notice: "Taken back: #{id} may be this statue again. The product is prepared again."
    end

    # Units the owner bought of a variant. Until StoreMate is connected a
    # person records them here (owner, 2026-12-10).
    def record_purchase
      variant = shop_variant or return back(alert: OTHER_VARIANT)
      recorded = decisions.record_purchase(variant, quantity: text_param(:quantity), purchased_on: text_param(:purchased_on), reference: text_param(:reference))
      back notice: recorded ? "Purchase saved. The shop does not have it yet. #{PlainWords.write_stock}" : "That purchase was saved already."
    end

    def void_purchase
      purchase = Purchase.where(shop_variant_id: @prepared.shop_variants.select(:id)).find_by(id: params[:purchase_id])
      return back(alert: "That purchase does not belong to this product. Load the page again.") unless purchase

      changed = decisions.void_purchase(purchase)
      back notice: changed ? "The purchase no longer counts. It stays in the list. #{PlainWords.write_stock}" : "That purchase was taken out before. Nothing was changed."
    end

    # The stock of a product the shop had becomes the import's (owner,
    # 2026-12-10): the person states the owner's own units of each variant,
    # on the reading of the shop the page showed.
    def take_over
      ids = @prepared.shop_variants.map { |variant| variant.id.to_s }
      decisions.take_over_stock(keyed(:units, ids), seen: keyed(:seen, ids))
      back notice: "The app keeps the stock from now on. #{PlainWords.write_stock}"
    end

    # The undo of a take-over (#51): the shop gets back what it had less what
    # was sold since. A maintenance run writes it, nothing here does.
    def give_back
      changed = decisions.give_stock_back
      return back(notice: "Nothing was changed: the app keeps no stock of this product, or it is being given back already.") unless changed
      kept = @prepared.shop_variants.reload.to_a
      if kept.none?(&:managed?)
        return back(notice: "The stock is the shop's again, and nothing is written. The shop did not answer the app's last write: compare the number below in Shopify.") if kept.any?(&:stock_answer_lost?)
        return back(notice: "The stock is the shop's again. The app had changed nothing of it, so nothing is written.")
      end

      back notice: "The stock is being given back. The shop does not have the numbers yet. #{PlainWords.write_stock}"
    end

    # A variant whose pair with the supplier's listing was lost (#51).
    def pair_again
      variant = shop_variant or return back(alert: OTHER_VARIANT)
      decisions.pair_again(variant, key: text_param(:listed))
      back notice: "The variant is paired with the listing again. #{PlainWords.write_stock}"
    end

    # A wrong pair is taken back; nothing pairs the variant again but a person.
    def release_pair
      variant = shop_variant or return back(alert: OTHER_VARIANT)
      decisions.release_pair(variant)
      back notice: "The pair is released. Choose the right variant under \"Pair with the listing again\"."
    end

    # A fixed amount off a variant's price (owner, 2026-12-10). Nothing is
    # sent: a confirmed dry run of keeping the stock and prices writes it, or
    # the scheduled run where the owner released the prices (#30, part 2).
    def set_discount
      variant = shop_variant or return back(alert: OTHER_VARIANT)
      changed = decisions.set_discount(variant, amount: text_param(:amount).to_s, ends_on: text_param(:ends_on))
      return back(notice: "Nothing was changed.") unless changed

      discount = variant.discounts.not_closed.last
      # Another last day, or the written amount again, is nothing to write.
      return back(notice: "Discount saved. Nothing changes in the shop now.") unless discount.run_due?(FeedSettings.business_day)

      back notice: "Discount saved. #{discount.written? ? 'The shop still has the discount from before.' : 'It is not in the shop yet.'} #{who_writes(variant)}"
    end

    def end_discount
      variant = shop_variant or return back(alert: OTHER_VARIANT)
      gone = variant.discounts.not_closed.last&.out_of_shop?
      changed = decisions.end_discount(variant)
      return back(notice: "There is no discount to end.") unless changed

      ended = variant.discounts.last
      return back(notice: "Discount closed. The shop no longer has this product or variant, so nothing is sent.") if gone

      back notice: ended.closed? ? "Discount ended. It was never in the shop." : "Discount ended. #{ended.unanswered? ? 'The shop did not answer its last write and may show it.' : 'The shop still shows it.'} #{who_writes(variant)}"
    end

    private

    # Who writes the variant's discount now, by what decides it (Admin::StockHelper#discount_writer).
    def who_writes(variant) = helpers.discount_writer(@prepared.reload, variant.discounts.not_closed.last)

    def set_product
      @product = Product.find(params[:product_id])
    end

    def set_prepared
      @prepared = Imports::Intake.linked(@product)
      redirect_to admin_product_preparation_path(@product), alert: "This product has not been prepared yet." unless @prepared
    end

    def decisions = Imports::Decisions.new(@prepared, by: current_admin.email)

    def shop_variant
      id = text_param(:shop_variant) or return nil
      @prepared.shop_variants.find_by(id: id)
    end

    # { "id" => value } for the variants of this product, from a nested parameter.
    def keyed(name, ids)
      value = params[name]
      value.is_a?(ActionController::Parameters) ? value.permit(*ids).to_h : {}
    end

    # Why this page may ask for no write now, whatever it would rest on, as a
    # sentence; nil when it may.
    def write_refusal
      return NOT_RELEASED unless FeedSettings.shopify_admin_push_enabled?
      return NOT_CONFIGURED unless FeedSettings.shopify_configured?

      BUSY if Shopify::Overview.new(@prepared).busy?
    end

    # Why no write may rest on the dry run now, as a sentence; nil when it may.
    def push_refusal(preview) = write_refusal || Shopify::Preview.refusal_with_plan(preview, @prepared)

    # Why "Push & activate" does not start, as a sentence; nil when it does.
    # The page's push and plan are the ones the button was shown with.
    def chain_refusal(offer)
      refusal = write_refusal || offer.refusal
      return refusal if refusal
      return Shopify::PushAndActivate::NOT_LATEST unless offer.basis.id.to_s == text_param(:basis_id)

      Shopify::PushAndActivate::PLAN_CHANGED unless offer.digest == text_param(:digest)
    end

    # The one place a write is queued: a request of this administrator for
    # this product, and the job that takes it up once.
    def queue_write(**attributes)
      request = @prepared.shop_push_requests.create!(dry_run: false, requested_by: current_admin.email, created_at: Time.current, **attributes)
      ShopPushJob.perform_later(request.id)
    end

    # The product of the shop the person chose, as the latest reading found it.
    def recorded_match
      id = text_param(:shop_product) or return nil
      row = Array(ShopPush.latest_reading(@prepared)&.matches).detect { |match| match["product_id"] == ShopProduct.gid(id) }
      row && Shopify::ExistingProducts::Match.recorded(row)
    end

    # After a decision that changes what a push would do and queues no
    # preparation, the shop is read again without a click (#97): a dry run
    # in a job, queries only. The request, or nil where none was queued.
    def read_again = Shopify::AutoPreview.request(@prepared.reload, by: current_admin.email)

    # What a decision changes reaches the SKUs with a run, never inside the
    # request. The run is told who asked: where it leaves the product ready,
    # the shop is read for them (ProductPreparationJob).
    def queue_run
      return if @prepared.held?

      @prepared.update_columns(run_requested_at: Time.current)
      ProductPreparationJob.perform_later(@prepared.id, by: current_admin.email)
    end

    def back(**flash)
      redirect_to admin_product_preparation_path(@product, anchor: "shop"), **flash
    end
  end
end
