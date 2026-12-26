module Imports
  # What a step works with: the prepared product, the supplier's listing it
  # is made from, and the means to ask a model.
  #
  # ai_blocker is the reason no model may be asked now (nil when one may).
  # run_key names the run (Imports::Runner, the scheduled run) where there is
  # one: a join a step makes names it in its log entry. records: the records
  # of the product's steps by name, in a survey, which only reads
  # (Pipeline#due_step); nil where a run works, and anywhere else.
  Context = Data.define(:prepared, :product, :client, :workspace, :ai_blocker, :now, :random, :directory, :run_key, :records) do
    def initialize(run_key: nil, records: nil, **attributes) = super(run_key: run_key, records: records, **attributes)

    # For a step that is asked about and not run (a page, a decision, a
    # count): it has the product and the time, and nothing to ask a model,
    # fetch a file or draw a number with.
    def self.reading(prepared)
      new(prepared: prepared, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
    end

    def today = FeedSettings.business_day(now)

    def require_model!
      raise Blocked.new(ai_blocker) if ai_blocker
    end
  end
end
