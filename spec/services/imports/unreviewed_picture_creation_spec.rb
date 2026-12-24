require "rails_helper"

# The images of a new product are sent with the write that creates it. So
# no product is created while the content review is due again (#120): a
# later step of the same run found a picture that is not the reviewed file
# (the optional one leaves the product ready), or the synchronisation read
# other images. Not by a person's push, not by the scheduled run.
RSpec.describe "Creating a product while its content review is due again" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:by) { "owner@example.com" }
  let(:now) { Time.current }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[Regular])
    stub_openai_pipeline
  end

  def ready_product(external_id)
    listing = supplier_listing(
      supplier: supplier, original_title: "【PRE-ORDER】Studio #{external_id.capitalize} 1:6 Figure #{external_id}", franchise: "Elden Ring", character: "Figure #{external_id}",
      studio: "Studio #{external_id.capitalize}", scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day", external_id: external_id,
      variants: [ { full_price: BigDecimal("300") } ]
    )
    prepared = prepare(listing).prepared
    expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [])
    prepared
  end

  # The optional step meets other bytes of every picture, under no hash of
  # the origin: none is known to be the reviewed file.
  def picture_found_changed(prepared)
    files = prepared.supplier_product.images.to_h { |image| [ image.id, "other bytes of image #{image.id}" ] }
    # No answer in the cache: the step fetches the photos to show them.
    AiResult.delete_all
    prepare(PreparedProduct.find(prepared.id), workspaces: workspaces_with(files: files), force: %w[image_order])
    expect(prepared.steps.find_by!(name: "image_order")).to have_attributes(status: "blocked", blocked_reason: "picture_changed")
    expect(prepared.reload.state).to eq("ready")
  end

  def open_shop
    @shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
  end

  attr_reader :shop

  def pipeline(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil)
  def dry_run(prepared) = Shopify::Push.new(by: by, client: shopify_client, seal: Seal::Client.new(token: nil)).call(prepared.reload)
  def write(prepared) = Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(prepared.reload)
  def blockers(push) = push.problems.select { |problem| problem["blocks"] }.to_h { |problem| [ problem["code"], problem["detail"] ] }

  describe Imports::Pipeline do
    it "names the content review while it would run, after the steps a creation is sent with, and nothing once it ran" do
      prepared = ready_product("found")
      expect(pipeline(prepared).due_for_creation).to be_nil

      picture_found_changed(prepared)

      expect(pipeline(prepared).due_for_creation).to eq("image_review")
      expect(described_class::REVIEW).to eq(Imports::Steps::ReviewImages.step_name)
      expect(described_class::CREATED_WITH).not_to include(described_class::REVIEW)

      prepare(PreparedProduct.find(prepared.id))
      expect(pipeline(prepared).due_for_creation).to be_nil
    end

    it "names it where the synchronisation read another hash or another image" do
      replaced = ready_product("replaced")
      replaced.supplier_product.images.first.update!(content_hash: "another")
      added = ready_product("added")
      create(:product_image, product: added.supplier_product, position: 5)

      expect([ replaced, added ].map { |prepared| pipeline(prepared).due_for_creation }).to eq(%w[image_review image_review])
      expect([ replaced, added ].map { |prepared| prepared.reload.state }).to eq(%w[ready ready])
    end
  end

  describe Shopify::Push do
    it "creates no product whose pictures the review has to look at again: a dry run and a write are blocked, and say what to do" do
      prepared = ready_product("found")
      open_shop
      picture_found_changed(prepared)

      push = dry_run(prepared)

      expect(push).to have_attributes(status: "blocked", action: "create")
      expect(blockers(push)).to eq(
        "preparation_due" => "The preparation is due (step \"image_review\"): a picture of the listing is not the file that was reviewed, or the listing's images changed, " \
                             "and no image is sent that the content review has to look at again. Prepare the product again (\"Prepare again\"), then read the shop again."
      )
      expect(write(prepared)).to have_attributes(status: "blocked")
      expect(shop.mutations).to be_empty
      expect(ShopProduct.count).to eq(0)
    end

    it "creates it once the review looked again" do
      prepared = ready_product("found")
      open_shop
      picture_found_changed(prepared)
      prepare(PreparedProduct.find(prepared.id))
      expect(prepared.reload.state).to eq("ready")

      expect(dry_run(prepared)).to have_attributes(status: "planned", action: "create")
    end

    it "does not block the push of a product the shop has" do
      prepared = ready_product("found")
      open_shop
      write(prepared)
      prepared.supplier_product.images.first.update!(content_hash: "another")
      expect(pipeline(prepared).due_for_creation).to eq("image_review")

      push = dry_run(prepared)

      expect(push.action).to eq("complete")
      expect(push.problems.map { |problem| problem["code"] }).not_to include("preparation_due")
    end

    it "sends no image to a product the shop has without one while the review is due, and sends them once it looked again" do
      prepared = ready_product("found")
      open_shop
      write(prepared)
      shop.product["media"] = []
      expect(dry_run(prepared).steps.map { |step| step["name"] }).to include("images")
      prepared.supplier_product.images.first.update!(content_hash: "another")
      shop.mutations.clear

      expect(write(prepared)).to have_attributes(status: "blocked", action: "complete")
      expect(blockers(dry_run(prepared)).fetch("preparation_due")).to match(/step "image_review"/)
      expect(shop.mutations).to be_empty

      prepare(PreparedProduct.find(prepared.id))
      expect(dry_run(prepared).steps.map { |step| step["name"] }).to include("images")
    end
  end

  describe Imports::Automation::DraftCheck do
    let(:check) { described_class.new(now: now, since: Date.new(2020, 1, 1)) }

    # The run's own dry run, made before the step found the picture.
    def own_dry_run(prepared)
      prepared.shop_pushes.create!(
        dry_run: true, status: "planned", action: "create", started_by: Imports::Automation::BY, problems: [],
        steps: [ { "name" => "create_product", "status" => "planned", "operation" => "CreateProduct" } ], created_at: now - 1.minute, updated_at: now - 1.minute, finished_at: now - 1.minute
      )
    end

    it "makes no draft in the run that found the picture, for the write too, and lets the product through once the review looked again" do
      prepared = ready_product("found")
      preview = own_dry_run(prepared)
      expect(check.refusal(prepared.reload, preview)).to be_nil
      picture_found_changed(prepared)

      expect(check.refusal(prepared.reload, preview)).to have_attributes(
        code: "preparation_due",
        detail: "The step \"image_review\" of its preparation is due: the run prepares it first, and creates no product without what the step writes."
      )
      expect(check.write_refusal(prepared, preview).code).to eq("preparation_due")
      expect(check.summary).to include("would_create" => 0, "waiting" => { "preparation_due" => 1 })

      prepare(PreparedProduct.find(prepared.id))
      expect(check.refusal(prepared.reload, own_dry_run(prepared))).to be_nil
    end
  end
end
