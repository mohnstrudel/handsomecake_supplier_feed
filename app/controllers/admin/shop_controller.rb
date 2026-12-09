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
  class ShopController < BaseController
    NOT_FOUND = "That product of the shop is not among those the latest reading found. Read the shop again.".freeze

    before_action :set_product
    before_action :set_prepared

    rescue_from Imports::Busy, Imports::Error, ActiveRecord::RecordInvalid do |error|
      message = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages.to_sentence : error.message
      back alert: message
    end

    # Reads the shop for the product, in a job: a dry run of the push.
    def preview
      return back(alert: "Shopify is not configured: the shop cannot be read. See docs/SHOPIFY.md.") unless FeedSettings.shopify_configured?
      return back(alert: "The shop is being read or written for this product already. Wait for it to finish.") if Shopify::Overview.new(@prepared).busy?

      request = @prepared.shop_push_requests.create!(dry_run: true, requested_by: current_admin.email, created_at: Time.current)
      ShopPreviewJob.perform_later(request.id)
      back notice: "Reading the shop… Nothing is written: this is a dry run."
    end

    # This product is the shop's product the person chose.
    def link
      match = recorded_match or return back(alert: NOT_FOUND)

      changed = Shopify::ProductLinks.link_match(@prepared, match, by: current_admin.email)
      back notice: changed ? "Linked to #{match.product_id} \"#{match.title}\". Read the shop again to see what it lacks." : "The product was linked to it already."
    end

    def unlink
      changed = decisions.unlink_shop_product
      back notice: changed ? "The link was removed." : "The product had no link."
    end

    # The shop's product the person chose is another statue than this one.
    def other_statue
      match = recorded_match or return back(alert: NOT_FOUND)

      changed = Shopify::ProductLinks.declare_other_statue(@prepared, match, by: current_admin.email)
      return back(notice: "That was said already.") unless changed

      if match.skus.any?
        queue_run
        back notice: "\"#{match.title}\" is another statue. It has the SKU #{match.skus.join(', ')}: the product is prepared again and gets a SKU of its own."
      else
        back notice: "\"#{match.title}\" is another statue: it no longer stands in the way. Read the shop again."
      end
    end

    def withdraw_other_statue
      id = ShopProduct.gid(text_param(:shop_product))
      changed = decisions.withdraw_other_statue(id)
      return back(notice: "Nothing was said about #{id}.") unless changed

      queue_run
      back notice: "#{id} is no longer said to be another statue. The product is prepared again."
    end

    private

    def set_product
      @product = Product.find(params[:product_id])
    end

    def set_prepared
      @prepared = Imports::Intake.linked(@product)
      redirect_to admin_product_preparation_path(@product), alert: "This product has not been prepared yet." unless @prepared
    end

    def decisions = Imports::Decisions.new(@prepared, by: current_admin.email)

    # The product of the shop the person chose, as the latest reading found it.
    def recorded_match
      id = text_param(:shop_product) or return nil
      row = Array(ShopPush.latest_reading(@prepared)&.matches).detect { |match| match["product_id"] == ShopProduct.gid(id) }
      row && Shopify::ExistingProducts::Match.recorded(row)
    end

    # What a decision changes reaches the SKUs with a run, never inside the request.
    def queue_run
      return if @prepared.held?

      @prepared.update_columns(run_requested_at: Time.current)
      ProductPreparationJob.perform_later(@prepared.id)
    end

    def back(**flash)
      redirect_to admin_product_preparation_path(@product, anchor: "shop"), **flash
    end
  end
end
