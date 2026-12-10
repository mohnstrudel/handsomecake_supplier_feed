module Imports
  # Prepares a batch of supplier listings, one after the other: each is
  # taken in (Imports::Intake) and prepared (Imports::Pipeline).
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

    def initialize(products:, client: nil, workspaces: Images::Workspace, run_key: nil, now: Time.current)
      @products = products
      @client = client
      @workspaces = workspaces
      @run_key = run_key
      @now = now
    end

    def call
      blocker = Pipeline.ai_blocker
      stopped = nil
      rows = []

      @products.each do |product|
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

    # One product that cannot be prepared does not end the batch.
    def prepare(product, blocker)
      prepared = Intake.call(product)
      result = Pipeline.new(prepared, client: @client, workspaces: @workspaces, ai_blocker: blocker, run_key: @run_key, now: @now).run
      [ Row.new(product: product, prepared: result.prepared, ran: result.ran, locked: result.locked, error: nil), result ]
    rescue StandardError => e
      EventLog.error("import.failed", product: product.id, error: e.class.name, message: e.message.to_s.truncate(200))
      [ Row.new(product: product, prepared: nil, ran: [], locked: false, error: "#{e.class.name}: #{e.message.to_s.truncate(200)}"), nil ]
    end
  end
end
