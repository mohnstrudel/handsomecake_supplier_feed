require "rails_helper"

# What the three writers do alike. What each of them writes, and what
# follows from an outcome, is in their own specs.
RSpec.describe Imports::Automation::OneWrite do
  let(:prepared) { create(:prepared_product) }
  let(:run) { ImportRun.create!(stage: "drafts", status: "running", trigger: "cli", started_at: Time.current, batch_limit: 1) }
  let(:attempt) do
    preview = prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: Imports::Automation::BY, finished_at: Time.current)
    ScheduledDraft.create!(prepared_product: prepared, import_run: run, preview: preview, shop_domain: "test-shop.myshopify.com", started_at: Time.current)
  end
  let(:client) { Struct.new(:error).new }
  # As little as a writer can be: it keeps what it is to decide on.
  let(:writer) do
    Class.new do
      include Imports::Automation::OneWrite

      attr_reader :decided

      def initialize(run, client)
        @run = run
        @now = -> { Time.current }
        @writer = Struct.new(:client).new(client)
      end

      def write(attempt, &) = with_outcome(attempt, &)
      def decide(*outcome) = @decided = outcome
      def log(...) = log_write("import.automation_draft", ...)
      def broke(...) = breakage(...)
    end.new(run, client)
  end

  def push(**attributes)
    prepared.shop_pushes.create!(dry_run: false, status: "failed", started_by: Imports::Automation::BY, finished_at: Time.current, **attributes)
  end

  it "saves what the run counted and noted so far before anything is sent, so that it is there also when the process dies during the write" do
    run.bump(:drafts_incomplete)
    run.note("draft_unknown", "Look in the shop.")

    writer.write(attempt) { @then = ImportRun.find(run.id) and nil }

    expect(@then.counts).to include("drafts_incomplete" => 1)
    expect(@then).to be_noted("draft_unknown")
  end

  describe "a write that raised" do
    let(:error) { RuntimeError.new("the connection broke") }

    it "keeps the push it recorded, and not a dry run after it" do
      writer.write(attempt) do
        @recorded = push
        push(dry_run: true, status: "planned")
        raise error
      end

      expect(attempt.reload).to have_attributes(status: "failed", shop_push: @recorded)
      expect(writer.decided).to eq([ prepared, nil, error ])
    end

    it "is not known where it recorded none, whatever was written before its dry run" do
      push(status: "done")

      writer.write(attempt) { raise error }

      expect(attempt.reload).to have_attributes(status: "unknown", shop_push: nil)
    end
  end

  it "logs a write with its status and steps, as a warning unless it is done, and one that raised with the class of the error" do
    logged = []
    allow(EventLog).to receive(:write) { |level, event, context| logged << [ level, event, context ] }

    writer.log(prepared, push(status: "done", steps: [ { name: "stock", status: "done" } ]), nil)
    writer.log(prepared, push(status: "incomplete"), nil)
    writer.log(prepared, nil, RuntimeError.new("the connection broke"))

    said = { run: run.id, prepared_product: prepared.id, error: nil, steps: [] }
    expect(logged).to eq([
      [ :info, "import.automation_draft", said.merge(status: "done", steps: [ "stock:done" ]) ],
      [ :warn, "import.automation_draft", said.merge(status: "incomplete") ],
      [ :warn, "import.automation_draft", said.merge(status: "error", error: "RuntimeError") ]
    ])
  end

  it "says how a write broke, and nothing of a push that ended otherwise" do
    expect(%w[done incomplete blocked failed].index_with { |status| writer.broke(push(status: status), nil) })
      .to eq("done" => nil, "incomplete" => nil, "blocked" => nil, "failed" => "failed")
    expect(writer.broke(nil, nil)).to eq("failed")

    client.error = Shopify::Error.new("Unavailable")
    expect(writer.broke(push(status: "incomplete"), nil)).to eq("met an error of the shop (Shopify::Error)")
    expect(writer.broke(nil, RuntimeError.new("the connection broke"))).to eq("broke off (RuntimeError)")
  end
end
