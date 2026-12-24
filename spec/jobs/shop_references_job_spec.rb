require "rails_helper"

# The button "Read the shop's entries again" (#73): the job reads the shop's
# references by queries, with a client built to read, and prepares the
# product afterwards, whatever the reading's outcome.
RSpec.describe ShopReferencesJob do
  let(:supplier) { create(:fnc_supplier) }
  let(:product) { supplier_listing(supplier: supplier, original_title: "Elden Ring Messmer 1/6", franchise: "Elden Ring", character: "Messmer", studio: "Dragon Studio", scale: "1:6") }
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }
  let(:prepared) { Imports::Intake.call(product).tap { |row| row.update_columns(run_requested_at: Time.current) } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
  end

  it "reads the shop's entries by queries alone, stores them and prepares the product" do
    stub_shop_references

    with_env(configured) { described_class.perform_now(prepared.id) }

    expect(shopify_operations).to all(start_with("Reference"))
    expect(Imports::ShopValues.new.names("edition")).to eq(%w[Naughty Regular])
    expect(prepared.reload).to have_attributes(run_requested_at: nil, state: "waiting")
    expect(prepared.steps.find_by(name: "variants")).to be_succeeded
    expect(openai_requests).to be_empty
  end

  # #97: who pressed the button is handed on to the preparation, which reads the shop for them where it leaves the product ready.
  it "hands on who pressed the button to the preparation, and nobody where it was not said" do
    stub_shop_references
    allow(ProductPreparationJob).to receive(:perform_now).and_call_original

    with_env(configured) { described_class.perform_now(prepared.id, by: "anna@example.com") }
    expect(ProductPreparationJob).to have_received(:perform_now).with(prepared.id, by: "anna@example.com")

    with_env(configured) { described_class.perform_now(prepared.id) }
    expect(ProductPreparationJob).to have_received(:perform_now).with(prepared.id, by: nil)
  end

  it "reads with a client built to read" do
    stub_shop_references
    expect(Shopify::ReferenceReading).to receive(:new).and_wrap_original do |original, client:, **options|
      expect(client).to be_read_only
      original.call(client: client, **options)
    end

    with_env(configured) { described_class.perform_now(prepared.id) }
  end

  it "prepares the product and stops the page waiting also where the reading failed, and stores nothing" do
    stub_shop_references("ReferenceLocations" => shopify_failure({ "message" => "Internal error" }))

    with_env(configured) { described_class.perform_now(prepared.id) }

    expect(ShopReference.count).to eq(0)
    expect(prepared.reload.run_requested_at).to be_nil
    expect(prepared.steps.find_by(name: "variants")).to be_succeeded
  end

  it "stops the page waiting where the preparation broke" do
    stub_shop_references
    allow(ProductPreparationJob).to receive(:perform_now).and_raise(RuntimeError, "broke")

    expect { with_env(configured) { described_class.perform_now(prepared.id) } }.to raise_error(RuntimeError)
    expect(prepared.reload.run_requested_at).to be_nil
  end

  it "reads and prepares nothing else without a product" do
    stub_shop_references

    with_env(configured) { described_class.perform_now }

    expect(ShopReference.count).to be_positive
    expect(PreparedProduct.count).to eq(0)
  end
end
