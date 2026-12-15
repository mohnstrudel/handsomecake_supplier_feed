module Imports
  # Prepares a batch of supplier listings, one after the other: each is
  # taken in (Imports::Intake) and prepared (Imports::Pipeline). A batch may
  # also hold prepared products, which are prepared as they are (the
  # scheduled run takes such products up again).
  #
  # Once a model cannot be asked any more (the budget is used up, the key is
  # rejected), the rest of the batch is prepared without model work instead
  # of running into the same wall product by product. When the supplier's
  # host refuses access, the batch ends.
  class Runner
    Row = Data.define(:product, :prepared, :ran, :locked, :error)
    Result = Data.define(:rows, :ai_stop, :stopped)

    # The listings a batch works on: the given ones, or the newest that are
    # extracted and still listed.
    def self.products(limit:, ids: [])
      scope = Product.published.includes(:supplier, :variants, :images)
      return scope.where(id: ids).order(:id).to_a if ids.any?

      scope.not_delisted.order(published_at: :desc, id: :desc).limit(limit).to_a
    end

    # ai_blocker: why no model may be asked from the start of the batch; by
    # default what the settings say (Pipeline.ai_blocker). The scheduled run
    # passes on what it knows already, a budget that is used up.
    def initialize(products:, client: nil, workspaces: Images::Workspace, run_key: nil, now: Time.current, ai_blocker: Pipeline.ai_blocker)
      @products = products
      @client = client
      @workspaces = workspaces
      @run_key = run_key
      @now = now
      @ai_blocker = ai_blocker
    end

    def call
      blocker = @ai_blocker
      stopped = nil
      rows = []

      @products.each do |product|
        # Model work switched off on the settings page during the batch
        # holds from the next product on (#76): the setting is read again.
        blocker ||= Pipeline.ai_blocker
        row, result = prepare(product, blocker)
        rows << row
        next unless result

        blocker ||= result.ai_stop
        if result.supplier_refused
          stopped = "The supplier's host refused access; nothing more was requested."
          break
        end
      end

      Result.new(rows: rows, ai_stop: blocker, stopped: stopped)
    end

    private

    # One product that cannot be prepared does not end the batch. An item is
    # a listing, or a prepared product; a row names the listing.
    def prepare(item, blocker)
      prepared = item.is_a?(PreparedProduct) ? item : Intake.call(item)
      result = Pipeline.new(prepared, client: @client, workspaces: @workspaces, ai_blocker: blocker, run_key: @run_key, now: @now).run
      [ Row.new(product: listing(item), prepared: result.prepared, ran: result.ran, locked: result.locked, error: nil), result ]
    rescue StandardError => e
      subject = item.is_a?(PreparedProduct) ? { prepared_product: item.id } : { product: item.id }
      EventLog.error("import.failed", **subject, error: e.class.name, message: e.message.to_s.truncate(200))
      [ Row.new(product: listing(item), prepared: nil, ran: [], locked: false, error: "#{e.class.name}: #{e.message.to_s.truncate(200)}"), nil ]
    end

    def listing(item) = item.is_a?(PreparedProduct) ? item.supplier_product : item
  end
end
