# Helpers for specs of the import layer's preparation. The model is the
# WebMock stand-in of AiHelpers, images come from FakeWorkspace, and the
# exchange rate is a stored row: nothing reaches the network.
module ImportHelpers
  # A supplier listing as the feed stores it after extraction.
  # variants: attributes per variant; images: how many gallery images.
  def supplier_listing(variants: [ {} ], images: 2, **attributes)
    product = create(:product, :published, **attributes)
    variants.each_with_index { |variant, index| create(:product_variant, product: product, position: index, **variant) }
    images.times { |index| create(:product_image, product: product, position: index) }
    product.reload
  end

  # The ECB rate prices are calculated with. Read today, so that no request is made.
  def store_rate(rate = "1.0865", date: Date.current)
    create(:exchange_rate, rate: BigDecimal(rate), rate_date: date, fetched_at: Time.current)
  end

  def model_client(**options)
    Ai::Client.new(provider: Ai::Providers::OpenAi.new(api_key: AiHelpers::TEST_API_KEY), **options)
  end

  def import_workspaces = (@import_workspaces ||= fake_workspaces)

  # Workspaces whose images behave as FakeWorkspace is told: failures:, unreadable:, files:.
  def workspaces_with(**options)
    factory = Object.new
    factory.define_singleton_method(:open) { |_supplier, &block| block.call(FakeWorkspace.new(**options)) }
    factory
  end

  # Always draws the surcharge at the given place of Pricing::Rules::SURCHARGES.
  def fixed_random(index)
    random = Object.new
    random.define_singleton_method(:random_number) { |_size| index }
    random
  end

  # Takes the listing in and runs its preparation; returns the pipeline's
  # result. model: false stands for IMPORT_AI_ENABLED being off.
  def prepare(listing, model: true, client: model_client, workspaces: import_workspaces, force: [], **options)
    prepared = listing.is_a?(PreparedProduct) ? listing : Imports::Intake.call(listing)
    Imports::Pipeline.new(prepared, client: client, workspaces: workspaces, ai_blocker: model ? nil : "ai_disabled", **options).run(force: force)
  end

  # The kinds of question the model was asked, in order.
  def asked = openai_requests.map { |body| openai_schema(body) }

  def step_states(prepared) = prepared.steps.reload.order(:id).pluck(:name, :status).to_h
  def codes(reasons) = reasons.map { |reason| reason["code"] }
end

RSpec.configure { |config| config.include ImportHelpers }
