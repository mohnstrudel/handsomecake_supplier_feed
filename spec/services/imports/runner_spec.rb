require "rails_helper"

RSpec.describe Imports::Runner do
  let(:supplier) { create(:fnc_supplier) }
  let(:model_allowed) { { "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  def listing(number, **attributes)
    supplier_listing(supplier: supplier, franchise: "Elden Ring", studio: "Studio #{number}", release_date: Date.new(2027, 6, 30), release_date_precision: "day", **attributes)
  end

  def run(products, workspaces: import_workspaces, env: model_allowed)
    with_env(env) { described_class.new(products: products, client: model_client(run_key: "prepare-test"), workspaces: workspaces, run_key: "prepare-test").call }
  end

  describe ".products" do
    it "takes the newest listings that are extracted and still listed" do
      old = listing(1, published_at: 3.days.ago)
      recent = listing(2, published_at: 1.hour.ago)
      listing(3, published_at: 1.minute.ago, delisted_at: Time.current)
      create(:product, supplier: supplier)

      expect(described_class.products(limit: 20)).to eq([ recent, old ])
      expect(described_class.products(limit: 1)).to eq([ recent ])
    end

    it "takes the listings that were asked for, whatever their age, if they are extracted" do
      first = listing(1, published_at: 3.days.ago)
      second = listing(2, published_at: 1.hour.ago, delisted_at: Time.current)
      pending = create(:product, supplier: supplier)

      expect(described_class.products(limit: 1, ids: [ second.id, first.id, pending.id, 0 ])).to eq([ first, second ])
    end
  end

  # #76: a job or a task that prepares several products sees model work
  # switched off on the settings page from the next product on.
  it "reads the model switch again before each product" do
    products = [ listing(1), listing(2) ]
    allow(Imports::Pipeline).to receive(:new).and_wrap_original do |original, *arguments, **options|
      original.call(*arguments, **options).tap do |pipeline|
        allow(pipeline).to receive(:run).and_wrap_original do |call|
          call.call.tap { store_setting_row("IMPORT_AI_ENABLED", "false") unless Setting.exists?(key: "IMPORT_AI_ENABLED") }
        end
      end
    end

    result = run(products)

    expect(result.ai_stop).to eq("ai_disabled")
    expect(result.rows.map { |row| row.prepared.state }).to eq(%w[ready waiting])
  end

  it "prepares each listing, one after the other" do
    products = [ listing(1), listing(2) ]

    result = run(products)

    expect(result).to have_attributes(ai_stop: nil, stopped: nil)
    expect(result.rows.map(&:product)).to eq(products)
    expect(result.rows.map { |row| row.prepared.state }).to eq(%w[ready ready])
    expect(result.rows.map(&:error)).to eq([ nil, nil ])
    expect(result.rows.map { |row| row.ran.size }).to eq([ 12, 12 ])
    expect(AiRequest.pluck(:run_key).uniq).to eq(%w[prepare-test])
  end

  it "does nothing a second time for listings that did not change" do
    products = [ listing(1), listing(2) ]
    run(products)
    requests = openai_requests.size

    result = nil
    expect { result = run(products) }.not_to change(AiRequest, :count)

    expect(result.rows.map(&:ran)).to eq([ [], [] ])
    expect(PreparedProduct.count).to eq(2)
    expect(openai_requests.size).to eq(requests)
  end

  it "asks no model unless the operator switched that on" do
    result = run([ listing(1), listing(2) ], env: { "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY })

    expect(result.ai_stop).to eq("ai_disabled")
    expect(result.rows.map { |row| row.prepared.state }).to eq(%w[waiting waiting])
    expect(result.rows.map { |row| row.prepared.variants.sole.price_status }).to eq(%w[calculated calculated])
    expect(openai_requests).to be_empty
  end

  it "asks no model without a key" do
    result = run([ listing(1) ], env: { "IMPORT_AI_ENABLED" => "true" })

    expect(result.ai_stop).to eq("ai_not_configured")
    expect(openai_requests).to be_empty
  end

  it "prepares the rest of the batch without model work once the budget is used up" do
    reservations = 0
    allow_any_instance_of(Ai::Budget).to receive(:reserve!).and_wrap_original do |original, *arguments, **options|
      reservations += 1
      raise Ai::BudgetExceededError.new("The daily budget is used up.", limit: :daily) if reservations > 1

      original.call(*arguments, **options)
    end

    result = run([ listing(1), listing(2), listing(3) ])

    expect(result.ai_stop).to eq("ai_budget")
    expect(reservations).to eq(2)
    expect(asked).to eq(%w[content_review])
    expect(result.rows.map { |row| row.prepared.state }).to eq(%w[waiting waiting waiting])
    expect(result.rows.map { |row| row.prepared.steps.find_by(name: "image_review").status }).to eq(%w[succeeded blocked blocked])
    expect(result.rows.last.prepared.steps.find_by(name: "image_review").blocked_reason).to eq("ai_budget")
    expect(result.rows.map { |row| row.prepared.variants.sole.price_status }).to eq(%w[calculated calculated calculated])
  end

  it "goes on with model work for the next listing when one product's own budget is used up" do
    allow_any_instance_of(Ai::Budget).to receive(:reserve!).and_wrap_original do |original, *arguments, **options|
      raise Ai::BudgetExceededError.new("The AI budget for this product is used up.", limit: :product) if options[:product]&.studio == "Studio 1"

      original.call(*arguments, **options)
    end

    result = run([ listing(1), listing(2) ])

    expect(result.ai_stop).to be_nil
    expect(result.rows.map { |row| row.prepared.state }).to eq(%w[waiting ready])
    expect(result.rows.first.prepared.steps.find_by(name: "image_review").blocked_reason).to eq("ai_product_budget")
  end

  it "starts without model work when it is told so, and prepares prepared products as they are" do
    prepared = Imports::Intake.call(listing(1))

    result = with_env(model_allowed) do
      described_class.new(products: [ prepared ], client: model_client, workspaces: import_workspaces, ai_blocker: "ai_budget").call
    end

    expect(result.ai_stop).to eq("ai_budget")
    expect(result.rows.sole).to have_attributes(product: prepared.supplier_product, prepared: prepared, error: nil)
    expect(prepared.steps.find_by(name: "image_review").blocked_reason).to eq("ai_budget")
    expect(openai_requests).to be_empty
  end

  it "goes on with the next listing when one cannot be prepared" do
    products = [ listing(1), listing(2) ]
    allow(Imports::Intake).to receive(:call).and_wrap_original do |original, product|
      raise ActiveRecord::StatementInvalid, "deadlock detected" if product == products.first

      original.call(product)
    end

    result = run(products)

    expect(result.rows.first).to have_attributes(prepared: nil, ran: [], error: "ActiveRecord::StatementInvalid: deadlock detected")
    expect(result.rows.last.prepared.state).to eq("ready")
    expect(result.stopped).to be_nil
  end

  it "ends the batch when the image host refuses access" do
    products = [ listing(1), listing(2) ]
    refusing = workspaces_with(failures: ProductImage.pluck(:id).index_with { Http::BlockedError.new("cdn answered HTTP 403", status: 403) })

    result = run(products, workspaces: refusing)

    expect(result.stopped).to eq("The supplier's host refused access; nothing more was requested.")
    expect(result.rows.map(&:product)).to eq([ products.first ])
    expect(PreparedProduct.count).to eq(1)
    expect(openai_requests).to be_empty
  end
end
