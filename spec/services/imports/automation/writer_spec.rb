require "rails_helper"

# The third place a client that may write is built (AGENTS.md): the
# scheduled run's writer, for a draft in the stage drafts and for the stock
# alone under IMPORT_AUTOMATION_STOCK (#30). Against the stand-in shop only.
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
end
