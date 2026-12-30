require "rails_helper"

# The third place a client that may write is built (AGENTS.md): the
# scheduled run's writer, for a draft in the stages drafts and activate, for
# the stock alone under IMPORT_AUTOMATION_STOCK (#30), and for the
# activation of a draft in the stage activate (#29). Against the stand-in
# shop only.
RSpec.describe Imports::Automation::Writer do
  let(:supplier) { create(:fnc_supplier) }
  let(:writer) { described_class.new(now: -> { Time.current }) }

  attr_reader :shop

  before do
    stub_stock_pipeline
    open_stock_shop
  end

  # P sold out at the supplier, and the scheduled run's own maintenance dry run of it.
  def due_with_dry_run(env = {})
    prepared = kept_product(0, supplier: supplier)
    supplier_says(prepared, availability: "out_of_stock")
    preview = with_env(stock_released.merge(env)) do
      Shopify::Push.new(by: Imports::Automation::BY, maintain: true, values: false, supplier_reader: ->(_ids) { [] }).call(prepared.reload)
    end
    expect(preview).to have_attributes(dry_run: true, status: "planned", action: "maintain")
    [ prepared.reload, preview ]
  end

  def stock(prepared, preview, env = {}) = with_env(stock_released.merge(env)) { writer.stock(prepared, preview) }
  def spy_on_clients
    allow(Shopify::Client).to receive(:new).and_call_original
    allow(Seal::Client).to receive(:new).and_call_original
  end

  it "writes the stock where the switch says true, with a Seal client that cannot write" do
    prepared, preview = due_with_dry_run
    spy_on_clients

    push = stock(prepared, preview)

    expect(push).to have_attributes(dry_run: false, status: "done", action: "maintain", started_by: Imports::Automation::BY)
    expect(shop.mutations.map(&:first)).to eq(%w[SetStock])
    expect(Shopify::Client).to have_received(:new).with(allow_mutations: true).once
    expect(Seal::Client).to have_received(:new).with(no_args).once
    expect(Seal::Client).not_to have_received(:new).with(hash_including(:allow_writes))
  end

  # The prices (#30, part 2): a kind of its own, under its own switch and the stock's.
  describe "the prices" do
    def due_prices
      prepared = kept_product(0, supplier: supplier)
      prepared.active_variants.sole.then { |variant| variant.update_columns(price_eur: variant.price_eur + 100) }
      shop.sell(sku_of(0), 2)
      preview = with_env(stock_released) do
        Shopify::Push.new(by: Imports::Automation::BY, maintain: true, values: :by_itself, supplier_reader: ->(_ids) { [] }).call(prepared.reload)
      end
      expect(preview).to have_attributes(dry_run: true, status: "planned", action: "maintain", prices_alone?: true)
      [ prepared.reload, preview ]
    end

    it "writes the prices and no stock where both switches say true, with a Seal client that cannot write" do
      prepared, preview = due_prices
      spy_on_clients
      push = with_env(stock_released.merge("IMPORT_AUTOMATION_PRICES" => "true")) { writer.prices(prepared, preview) }

      expect(push).to have_attributes(dry_run: false, status: "done", prices_alone?: true)
      expect(shop.mutations.map(&:first)).to eq(%w[UpdateVariants])
      expect(Shopify::Client).to have_received(:new).with(allow_mutations: true).once
      expect(Seal::Client).not_to have_received(:new).with(hash_including(:allow_writes))
    end

    [ {}, { "IMPORT_AUTOMATION_PRICES" => "yes" }, { "IMPORT_AUTOMATION_PRICES" => "true", "IMPORT_AUTOMATION_STOCK" => "false" }, { "IMPORT_AUTOMATION_PRICES" => "true", "IMPORT_AUTOMATION" => "off" },
      { "IMPORT_AUTOMATION_PRICES" => "true", "IMPORT_AUTOMATION_SHOP" => "other.myshopify.com" } ].each do |env|
      it "builds no writing client and sends nothing with #{env.inspect}" do
        prepared, preview = due_prices
        spy_on_clients
        push = with_env(stock_released.merge(env)) { writer.prices(prepared, preview) }

        expect(push.status).to eq("blocked")
        expect(shop.mutations).to be_empty
        expect(Shopify::Client).not_to have_received(:new)
      end
    end

    it "writes nothing where the shop is not what the dry run showed, and nothing on a dry run of the stock" do
      prepared, preview = due_prices
      prepared.active_variants.sole.then { |variant| variant.update_columns(price_eur: variant.price_eur + 1) }
      released = stock_released.merge("IMPORT_AUTOMATION_PRICES" => "true")
      expect(with_env(released) { writer.prices(prepared.reload, preview) }).to have_attributes(status: "blocked", problems: include(a_hash_including("code" => "preview_outdated")))

      stock = with_env(released) { Shopify::Push.new(by: Imports::Automation::BY, maintain: true, values: false, supplier_reader: ->(_ids) { [] }).call(prepared.reload) }
      expect(with_env(released) { writer.prices(prepared.reload, stock) }.status).to eq("blocked")
      expect(shop.mutations).to be_empty
    end
  end

  [ nil, "false", "yes", "1", "on" ].each do |value|
    it "builds no writing client and sends nothing where IMPORT_AUTOMATION_STOCK is #{value.inspect}" do
      prepared, preview = due_with_dry_run
      spy_on_clients

      push = stock(prepared, preview, "IMPORT_AUTOMATION_STOCK" => value)

      expect(push).to have_attributes(status: "blocked")
      expect(push.blockers.map { |problem| problem["code"] }).to eq([ "push_not_confirmed" ])
      expect(Shopify::Client).not_to have_received(:new)
      expect(shop.mutations).to be_empty
    end
  end

  it "writes no stock in the stage off, and no draft in the stage dry_run" do
    prepared, preview = due_with_dry_run
    spy_on_clients

    expect(stock(prepared, preview, "IMPORT_AUTOMATION" => "off").blockers.map { |problem| problem["code"] }).to eq([ "push_not_confirmed" ])
    expect(with_env(stock_released) { writer.draft(prepared, preview) }.blockers.map { |problem| problem["code"] }).to eq([ "push_not_confirmed" ])
    expect(Shopify::Client).not_to have_received(:new)
    expect(shop.mutations).to be_empty
  end

  it "refuses another shop, and a dry run of another product" do
    prepared, preview = due_with_dry_run
    other = create(:prepared_product)
    spy_on_clients

    expect(stock(prepared, preview, "IMPORT_AUTOMATION_SHOP" => "other-shop.myshopify.com").blockers.map { |problem| problem["code"] }).to eq([ "push_not_confirmed" ])
    expect(stock(other, preview).blockers.map { |problem| problem["code"] }).to eq([ "push_not_confirmed" ])
    expect(Shopify::Client).not_to have_received(:new)
    expect(shop.mutations).to be_empty
  end

  it "writes nothing on a person's dry run, nor on its own of more than half an hour ago" do
    prepared, preview = due_with_dry_run
    persons = with_env(stock_released) { Shopify::Push.new(by: ScheduledStockHelpers::PERSON, maintain: true, supplier_reader: ->(_ids) { [] }).call(prepared) }
    expect(stock(prepared.reload, persons).blockers.map { |problem| problem["code"] }).to include("preview_outdated")

    own = with_env(stock_released) { Shopify::Push.new(by: Imports::Automation::BY, maintain: true, values: false, supplier_reader: ->(_ids) { [] }).call(prepared.reload) }
    expect(own).to have_attributes(status: "planned")
    expect(preview).not_to eq(own)
    travel_to(31.minutes.from_now) do
      expect(stock(prepared.reload, own).blockers.map { |problem| problem["code"] }).to include("preview_outdated")
    end
    expect(shop.mutations).to be_empty
  end

  # Each kind under its own release (#29): a draft in drafts and activate, an activation in activate alone.
  it "releases a draft in the stages drafts and activate, and an activation in activate alone" do
    { "off" => [ false, false ], "dry_run" => [ false, false ], "drafts" => [ true, false ], "activate" => [ true, true ], "publish" => [ false, false ], nil => [ false, false ] }
      .each do |stage, (draft, activation)|
        released = with_env("IMPORT_AUTOMATION" => stage) { described_class::RELEASES.slice(:draft, :activation).transform_values(&:call).values }
        expect(released).to eq([ draft, activation ]), stage.inspect
      end
  end

  describe "an activation" do
    # A draft the import created, in stock at the supplier, and the scheduled run's own activation dry run of it.
    def draft_with_dry_run
      prepared = kept_product(0, supplier: supplier, availability: "in_stock")
      preview = with_env(stock_released(stage: "activate")) { Shopify::Push.new(by: Imports::Automation::BY, activate: true).call(prepared.reload) }
      expect(preview).to have_attributes(dry_run: true, status: "planned", action: "activate")
      [ prepared.reload, preview ]
    end

    def activation(prepared, preview, env = {}) = with_env(stock_released(stage: "activate").merge(env)) { writer.activation(prepared, preview) }

    it "sends the status and nothing else in the stage activate, with a Seal client that cannot write" do
      prepared, preview = draft_with_dry_run
      spy_on_clients

      push = activation(prepared, preview)

      expect(push).to have_attributes(dry_run: false, status: "done", action: "activate", started_by: Imports::Automation::BY, product_status: "ACTIVE")
      expect(shop.mutations).to eq([ [ "UpdateProduct", { "product" => { "id" => shop.product["id"], "status" => "ACTIVE" } } ] ])
      expect(Shopify::Client).to have_received(:new).with(allow_mutations: true).once
      expect(Seal::Client).to have_received(:new).with(no_args).once
      expect(Seal::Client).not_to have_received(:new).with(hash_including(:allow_writes))
    end

    %w[off dry_run drafts publish].each do |stage|
      it "builds no writing client and sends nothing in the stage #{stage}" do
        prepared, preview = draft_with_dry_run
        spy_on_clients

        push = activation(prepared, preview, "IMPORT_AUTOMATION" => stage)

        expect(push.blockers.map { |problem| problem["code"] }).to eq([ "push_not_confirmed" ])
        expect(Shopify::Client).not_to have_received(:new)
        expect(shop.mutations).to be_empty
      end
    end

    it "refuses another shop, a dry run of another product, and a dry run of another kind" do
      prepared, preview = draft_with_dry_run
      # A maintenance dry run that would send something: the listing sold out.
      supplier_says(prepared, availability: "out_of_stock")
      maintenance = with_env(stock_released(stage: "activate")) do
        Shopify::Push.new(by: Imports::Automation::BY, maintain: true, values: false, supplier_reader: ->(_ids) { [] }).call(prepared)
      end

      refused = activation(prepared.reload, maintenance).blockers.sole
      expect(refused["code"]).to eq("preview_outdated")
      expect(refused["detail"]).to eq("The preview was of a maintenance run, and this is an activation: read the shop again.")
      expect(activation(prepared, preview, "IMPORT_AUTOMATION_SHOP" => "other-shop.myshopify.com").blockers.map { |problem| problem["code"] }).to eq([ "push_not_confirmed" ])
      expect(activation(create(:prepared_product), preview).blockers.map { |problem| problem["code"] }).to eq([ "push_not_confirmed" ])
      expect(shop.mutations).to be_empty
      expect(shop.product["status"]).to eq("DRAFT")
    end
  end
end
