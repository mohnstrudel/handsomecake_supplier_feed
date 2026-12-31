module Admin
  # The readings of StoreMate's API (#21; docs/SHOPIFY.md, "StoreMate over its
  # API"): the button that asks for one, what a reading says, and a person's
  # answer to one far from the reading before it. The page "Purchases" lists
  # them (StoremateUploadsController).
  #
  # No action asks StoreMate inside the request, records a purchase or
  # writes stock: "create" queues a job.
  class StoremateReadingsController < BaseController
    USED = "Your units are taken from this reading from now on.".freeze
    NOT_USED = "This is the last good reading now, but it is not used: your units come from the export you uploaded. “Where your units come from” changes that.".freeze
    private_constant :USED, :NOT_USED
    OUT_OF_DATE = "Nothing was changed: this reading does not wait any more, or StoreMate is being read right now. Look again.".freeze

    def show
      @upload = StoremateUpload.readings.where.not(state: "refused").find(params[:id])
      return unless @upload.rows?

      @holdings = Stock::Storemate::Holdings.new(@upload)
      @list = @holdings.lists.include?(text_param(:list)) ? text_param(:list) : @holdings.lists.first
      @entries = page_of(@holdings.list(@list))
    end

    def create
      return redirect_to(admin_storemate_uploads_path, alert: "StoreMate was not asked: reading it is switched off, or the app has no access to it. Look at the page “Settings”.") unless helpers.storemate_readable?

      StoremateReadingJob.perform_later
      redirect_to admin_storemate_uploads_path(asked: Time.current.to_i), notice: "The app reads StoreMate now. Nothing is written to the shop."
    end

    def use
      done = Stock::Storemate::CountedReading.new.use(params[:id].to_i, by: current_admin.email)
      answered(done, [ FeedSettings.storemate_api_counts? ? USED : NOT_USED, "No purchase was recorded and no stock was written.", done&.counts ].compact.join(" "))
    end

    def leave
      answered(Stock::Storemate::Reading.new.leave(params[:id].to_i, by: current_admin.email), "The reading was left alone: the one before it stays. If StoreMate says something else, the app asks again.")
    end

    private

    def answered(done, notice)
      redirect_to admin_storemate_uploads_path, **(done ? { notice: notice } : { alert: OUT_OF_DATE })
    end
  end
end
