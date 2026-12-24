require "rails_helper"

# Reading the listings behind the shop's stock again, through the
# synchronisation and nothing else.
RSpec.describe Stock::SupplierCheck do
  let!(:supplier) { create(:fnc_supplier) }
  let(:fixtures) { %w[ruri naruto_in_stock yagami messmer] }

  before do
    stub_fnc_robots
    stub_fnc_catalog_pages([ fixtures ])
    fixtures.each { |name| stub_fnc_product(name) }
    Synchronization::Runner.new(supplier, mode: "incremental", trigger: "spec").call
    supplier.products.update_all(last_scraped_at: 2.days.ago)
  end

  def product(name) = supplier.products.find_by!(external_id: fnc_id(name))
  def reads(name) = a_request(:get, fnc_url(name))

  # A prepared product of the listing; with managed: a variant of it whose stock the import manages.
  def prepared!(name, managed: false)
    prepared = Imports::Intake.call(product(name))
    return prepared unless managed

    variant = create(:prepared_variant, prepared_product: prepared)
    variant.sources.create!(product_variant: product(name).variants.first, role: "base")
    link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{prepared.id}", origin: "created", linked_by: "owner@example.com")
    link.shop_variants.create!(
      prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{variant.id}", inventory_item_id: "gid://shopify/InventoryItem/#{variant.id}",
      basis: "created", location_id: "gid://shopify/Location/11", managed_since: 1.week.ago, managed_by: "owner@example.com", purchases_count_from: 1.week.ago.to_date
    )
    prepared
  end

  it "reads the listings behind managed variants first, a batch at a time, through a refresh of the synchronisation" do
    prepared!("ruri")
    prepared!("yagami", managed: true)

    runs = described_class.new(batch_size: 1, trigger: "spec").call

    expect(runs.sole).to have_attributes(mode: "refresh", trigger: "spec", status: "succeeded", options: { "product_ids" => [ product("yagami").id ], "detail_limit" => 1 })
    expect(reads("yagami")).to have_been_made.twice
    expect(reads("ruri")).to have_been_made.once
    expect(product("yagami").last_scraped_at).to be > 1.minute.ago
  end

  it "reads the other prepared products' listings next, and leaves every other listing to the refresh" do
    prepared!("ruri")
    prepared!("yagami", managed: true)

    described_class.new(batch_size: 10, trigger: "spec").call

    expect(reads("yagami")).to have_been_made.twice
    expect(reads("ruri")).to have_been_made.twice
    expect(reads("naruto_in_stock")).to have_been_made.once
    expect(reads("messmer")).to have_been_made.once
  end

  it "leaves the listings of an excluded prepared product to the refresh, unless the import keeps stock behind them" do
    excluded = prepared!("ruri")
    create(:prepared_variant, prepared_product: excluded).sources.create!(product_variant: product("ruri").variants.first, role: "base")
    excluded.update_columns(state: "excluded")
    prepared!("yagami", managed: true).update_columns(state: "excluded")

    described_class.new(batch_size: 10, trigger: "spec").call

    expect(reads("ruri")).to have_been_made.once
    expect(reads("yagami")).to have_been_made.twice
  end

  # With many take-overs the batch does not reach every listing in a day (#51).
  it "reads those behind created products first, then taken-over ones with units on offer, then the empty ones" do
    %w[ruri yagami messmer].each { |name| prepared!(name, managed: true) }
    variants = %w[ruri yagami messmer].index_with { |name| ShopVariant.joins(prepared_variant: { sources: :product_variant }).find_by!(product_variants: { product_id: product(name).id }) }
    variants["ruri"].update!(basis: "paired", shop_available: 0)
    variants["yagami"].update!(basis: "paired", shop_available: 1)
    variants["messmer"].update!(shop_available: 0)
    product("ruri").update_columns(last_scraped_at: 9.days.ago)
    product("yagami").update_columns(last_scraped_at: 5.days.ago)
    prepared!("naruto_in_stock")

    expect(described_class.new.due).to eq(%w[messmer yagami ruri naruto_in_stock].map { |name| product(name) })
    expect(described_class.new(batch_size: 2).due).to eq(%w[messmer yagami].map { |name| product(name) })
  end

  it "does not read a listing again that was read within the day" do
    prepared!("yagami", managed: true)
    product("yagami").update_columns(last_scraped_at: 2.hours.ago)

    expect(described_class.new(trigger: "spec").call).to eq([])
    expect(reads("yagami")).to have_been_made.once
  end

  # The daily run goes on at its next tick with what a tick did not get to.
  it "leaves out the listings whose reading began since a moment, when told, and keeps the runners' own limit" do
    prepared!("ruri")
    prepared!("yagami", managed: true)
    supplier.products.update_all(last_attempted_at: 2.days.ago)
    product("yagami").update_columns(last_attempted_at: 5.minutes.ago)

    check = described_class.new(trigger: "spec", not_attempted_since: 10.minutes.ago)

    expect(check.due).to eq([ product("ruri") ])
    expect(described_class.new(trigger: "spec").due).to eq([ product("yagami"), product("ruri") ])
    expect(check.call.sole.options).to eq("product_ids" => [ product("ruri").id ], "detail_limit" => 1)
  end

  it "shares max_runtime among the runners of every supplier, each given what is left, never no limit" do
    other = create(:supplier)
    listings = [ product("yagami"), create(:product, :published, supplier: other) ]
    allow_any_instance_of(described_class).to receive(:due).and_return(listings)
    clock = [ 50.0 ]
    allow(Process).to receive(:clock_gettime).and_wrap_original do |original, *arguments|
      arguments == [ Process::CLOCK_MONOTONIC ] ? clock.first : original.call(*arguments)
    end
    given = []
    allow(Synchronization::Runner).to receive(:new) do |_supplier, **arguments|
      given << arguments[:options][:max_runtime]
      runner = double("runner")
      allow(runner).to receive(:call) { clock[0] += 400 }
      runner
    end

    described_class.new(trigger: "spec", max_runtime: 300).call

    expect(given).to eq([ 300, described_class::MIN_RUNTIME ])
  end

  it "asks no model, prepares nothing and writes nothing to the shop when stock, availability and price changed" do
    prepared!("yagami", managed: true)
    yagami = product("yagami")
    yagami.update_columns(availability: "out_of_stock", stock_quantity: 7)
    yagami.variants.update_all(full_price: BigDecimal("1.00"), stock_quantity: 7)
    stub_request(:any, /api\.openai\.com/)
    stub_request(:any, /myshopify\.com/)

    run = described_class.new(trigger: "spec").call.sole

    expect(run).to have_attributes(status: "succeeded", products_updated: 1)
    expect(yagami.reload.availability).not_to eq("out_of_stock")
    expect(yagami.variants.pluck(:full_price)).not_to include(BigDecimal("1.00"))
    expect(a_request(:any, /api\.openai\.com/)).not_to have_been_made
    expect(a_request(:any, /myshopify\.com/)).not_to have_been_made
    expect(AiRequest.count).to eq(0)
    expect(ImportStep.count).to eq(0)
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
  end
end
