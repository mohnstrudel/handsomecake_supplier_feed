module Admin
  # The page "Purchases" (#107, #21; docs/SHOPIFY.md, "StoreMate's export",
  # "StoreMate over its API"): which source says what the owner has, the
  # readings of StoreMate's API (StoremateReadingsController), and the
  # upload: a person uploads StoreMate's purchases export, looks at what it
  # says, and takes it into use.
  #
  # The files are read in the request that uploads them
  # (Stock::Storemate::Intake) and nothing of them is kept but what the
  # tables have. No action asks the shop, StoreMate or the supplier, queues a
  # job, records a purchase or writes stock. A flash holds sentences of this
  # application only, never a cell or the name of a file.
  class StoremateUploadsController < BaseController
    OUT_OF_DATE = "The page was out of date. Look again.".freeze
    # How long the page looks for the reading it asked for: longer than StoreMate may take.
    WAIT = 3.minutes

    # The numbers of the page are added up in the database: it loads no purchase.
    def index
      @current, @preview, @kept, @waiting = [ StoremateUpload.current, StoremateUpload.preview, StoremateUpload.reading, StoremateUpload.waiting ].map { |upload| upload && Stock::Storemate::Figures.new(upload) }
      @last = StoremateUpload.last_reading
      @counts = Stock::Storemate::Comparison.new(reading: @kept&.upload).numbers
      @asked = asked?
      @warehouses = StoremateWarehouse.by_name.order(:name)
      @earlier = paginate(StoremateUpload.where(state: %w[replaced discarded]).recent)
    end

    def show
      @upload = StoremateUpload.uploaded.find(params[:id])
      return unless @upload.rows?

      @holdings = Stock::Storemate::Holdings.new(@upload)
      @list = Stock::Storemate::Holdings::LISTS.include?(text_param(:list)) ? text_param(:list) : Stock::Storemate::Holdings::LISTS.first
      @entries = page_of(@holdings.list(@list))
    end

    def create
      upload = Stock::Storemate::Intake.new(by: current_admin.email).call(purchases: params[:purchases_file], sales: params[:sales_file])
      redirect_to admin_storemate_upload_path(upload), notice: "The files were read. Look at what they say: nothing counts before you confirm."
    rescue Stock::Storemate::Refused => e
      redirect_to admin_storemate_uploads_path, alert: e.message
    end

    # Takes the preview into use: the one act of this page with an effect,
    # the proposals at "Take the stock over".
    def confirm
      changed do |upload|
        holdings = Stock::Storemate::Holdings.new(upload)
        next redirect_to admin_storemate_upload_path(upload), alert: OUT_OF_DATE unless upload.read? && holdings.basis == text_param(:basis)
        next redirect_to admin_storemate_upload_path(upload), alert: "The export has no purchase that could be read. It cannot be put in use." unless upload.usable?
        next redirect_to admin_storemate_upload_path(upload), alert: "A warehouse has no decision. Nothing is counted before." unless holdings.decided?

        upload.use!(by: current_admin.email)
        EventLog.info("stock.storemate_confirmed", upload: upload.id, purchases: upload.purchases_count, units: holdings.totals.units, free: holdings.totals.free)
        redirect_to admin_storemate_upload_path(upload), notice: "#{FeedSettings.storemate_api_counts? ? NOT_USED : USED} No purchase was recorded and no stock was written."
      end
    end

    # Discards the preview: its rows are deleted, its row and counts stay.
    def destroy
      changed do |upload|
        next redirect_to admin_storemate_uploads_path, alert: OUT_OF_DATE unless upload.read?

        upload.discard!
        redirect_to admin_storemate_uploads_path, notice: "The upload was discarded."
      end
    end

    USED = "The export is in use: \"Take the stock over\" proposes its free units.".freeze
    NOT_USED = "The export is confirmed, but not used: the app takes your units from its own readings of StoreMate. The page \"Purchases\" changes that.".freeze
    private_constant :USED, :NOT_USED

    private

    def asked?
      at = text_param(:asked).to_i
      at.positive? && Time.current - Time.zone.at(at) < WAIT && (@last.nil? || @last.last_read_at < Time.zone.at(at))
    end

    # The upload as it is once nobody else works on one.
    def changed
      Stock::Storemate::Lock.with_upload_lock do |acquired|
        next redirect_to admin_storemate_uploads_path, alert: Stock::Storemate::Intake::BUSY unless acquired

        yield StoremateUpload.uploaded.find(params[:id])
      end
    end
  end
end
