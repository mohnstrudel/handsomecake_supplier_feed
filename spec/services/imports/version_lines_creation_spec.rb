require "rails_helper"
require Rails.root.join("db/migrate/20261223170100_record_version_lines_before")

# The lines of the letters are sent with the write that creates a product,
# and nothing adds them to a product the shop has (#117). So no product is
# created while the step that writes them is due: not by a person's push,
# not by the scheduled run. A product without a letter is not held back.
RSpec.describe "Creating a product while its version lines are due" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:by) { "owner@example.com" }
  let(:now) { Time.current }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[A B Regular Naughty])
    stub_openai_pipeline
  end

  # A product as the code before the step left it: every other step's
  # record as it is, none of this step, no line.
  def left_before(values, external_id:)
    listing = supplier_listing(
      supplier: supplier, original_title: "【PRE-ORDER】Studio #{external_id.capitalize} 1:6 Pair #{external_id}", franchise: "Elden Ring", character: "Pair #{external_id}", studio: "Studio #{external_id.capitalize}",
      scale: "1:6", release_date: Date.new(2027, 6, 30), release_date_precision: "day", external_id: external_id,
      variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }
    )
    prepared = prepare(listing).prepared
    PreparedVersionLine.where(prepared_product: prepared).delete_all
    prepared.steps.where(name: "version_lines").delete_all
    Imports::State.refresh!(prepared.reload)
    expect(prepared.reload).to have_attributes(state: "ready", review_reasons: [])
    prepared
  end

  # The stand-in shop, with the letters among its editions (it has Regular and Naughty).
  def open_shop
    @shop = WritableShop.new(self)
    %w[A B].each_with_index { |name, index| shop.entries << { "id" => "gid://shopify/Metaobject/#{4900 + index}", "handle" => name.downcase, "displayName" => name, "type" => "edition" } }
    Shopify::ReferenceSync.call(client: shopify_client)
    shopify_requests.clear
  end

  attr_reader :shop

  def pipeline(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil)
  def dry_run(prepared) = Shopify::Push.new(by: by, client: shopify_client, seal: Seal::Client.new(token: nil)).call(prepared.reload)
  def write(prepared) = Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(prepared.reload)
  def blockers(push) = push.problems.select { |problem| problem["blocks"] }.to_h { |problem| [ problem["code"], problem["detail"] ] }
  def migrate = RecordVersionLinesBefore.new.tap { |migration| migration.verbose = false }.up

  let(:lettered) { left_before([ "A: Tokomaki", "B: Sufolaki" ], external_id: "lettered") }
  let(:plain) { left_before(%w[Regular Naughty], external_id: "plain") }

  describe Imports::Pipeline do
    it "says that the step is due for a lettered product without its record, and not for one without a letter the deploy marked" do
      lettered
      plain
      migrate

      expect([ pipeline(lettered).due?("version_lines"), pipeline(lettered).due_for_creation ]).to eq([ true, "version_lines" ])
      expect([ pipeline(plain).due?("version_lines"), pipeline(plain).due_for_creation ]).to eq([ false, nil ])
      expect(described_class::CREATED_WITH).to eq(%w[version_lines])
      expect(described_class::CREATED_WITH - described_class::STEP_NAMES).to be_empty
    end

    it "names the lines before the content review where both are due (#120)" do
      lettered.supplier_product.images.first.update!(content_hash: "another")

      expect([ pipeline(lettered).due?("version_lines"), pipeline(lettered).due?("image_review") ]).to eq([ true, true ])
      expect(pipeline(lettered).due_for_creation).to eq("version_lines")
    end

    it "asks about that step alone: whatever is due before it, and without reading another step's input" do
      first = described_class::STEP_NAMES.first
      lettered.steps.find_by!(name: first).update_columns(input_fingerprint: "0" * 64)
      expect(pipeline(lettered).due_step).to eq(first)
      (described_class::STEPS - [ Imports::Steps::ExplainVersions ]).each { |step| expect_any_instance_of(step).not_to receive(:input) }

      expect(pipeline(lettered).due?("version_lines")).to be(true)
    end

    it "says no once the step ran, while the product is held, while the step waits for the variants, and for a name that is no step" do
      prepare(lettered)
      expect(pipeline(lettered).due?("version_lines")).to be(false)

      waiting = left_before([ "A: Tokomaki", "B: Sufolaki" ], external_id: "waiting")
      waiting.steps.find_by!(name: "variant_values").update_columns(status: "blocked", blocked_reason: "ai_disabled")
      held = left_before([ "A: Tokomaki", "B: Sufolaki" ], external_id: "held")
      held.update_columns(hold: "paused")

      expect([ waiting, held ].map { |prepared| pipeline(prepared).due_for_creation }).to eq([ nil, nil ])
      expect(pipeline(lettered).due?("no_such_step")).to be(false)
    end
  end

  describe Shopify::Push do
    # The shop is opened once the products are prepared: its reading replaces the entries the preparation read.
    before do
      lettered
      plain
      open_shop
    end

    it "creates no lettered product whose lines are not written: a dry run and a write are blocked, and say what to do" do
      push = dry_run(lettered)

      expect(push).to have_attributes(status: "blocked", action: "create")
      expect(blockers(push)).to eq(
        "preparation_due" => "The preparation is due (step \"version_lines\"): what it writes is sent with the write that creates the product, and nothing adds it " \
                             "afterwards. Prepare the product again (\"Prepare again\"), then read the shop again."
      )
      expect(write(lettered)).to have_attributes(status: "blocked")
      expect(shop.mutations).to be_empty
      expect(ShopProduct.count).to eq(0)
      # A push prepares nothing.
      expect(lettered.steps.where(name: "version_lines")).to be_empty
    end

    it "creates it with its list once the preparation wrote the lines" do
      prepare(lettered)

      expect(dry_run(lettered)).to have_attributes(status: "planned", action: "create")
      write(lettered)

      expect(shop.sent("CreateProduct").sole["input"]["descriptionHtml"]).to end_with("<h4>Versions</h4>\n<ul>\n  <li>A: Tokomaki</li>\n  <li>B: Sufolaki</li>\n</ul>")
    end

    it "holds no product back that has no letter: the deploy's marker stands for the step" do
      plain
      migrate

      push = dry_run(plain)

      expect(push).to have_attributes(status: "planned", action: "create")
      expect(push.problems.map { |problem| problem["code"] }).not_to include("preparation_due")
    end

    it "does not wait for another step that is due, as before: only what is created with the product" do
      prepare(lettered)
      lettered.steps.find_by!(name: "copy").update_columns(input_fingerprint: "0" * 64)
      expect(pipeline(lettered).due_step).to eq("copy")

      expect(dry_run(lettered).status).to eq("planned")
    end

    it "does not block the push of a product the shop has: it is completed, and its description there is the shop's" do
      prepare(lettered)
      write(lettered)
      PreparedVersionLine.where(prepared_product: lettered).delete_all
      lettered.steps.where(name: "version_lines").delete_all
      expect(pipeline(lettered).due_for_creation).to eq("version_lines")

      push = dry_run(lettered)

      expect(push.action).to eq("complete")
      expect(push.problems.map { |problem| problem["code"] }).not_to include("preparation_due")
    end
  end

  describe Imports::Automation::DraftCheck do
    let(:check) { described_class.new(now: now, since: Date.new(2020, 1, 1)) }

    # The run's own dry run, made before the step became due.
    def own_dry_run(prepared, status: "planned", problems: [])
      prepared.shop_pushes.create!(
        dry_run: true, status: status, action: "create", started_by: Imports::Automation::BY, problems: problems,
        steps: [ { "name" => "create_product", "status" => "planned", "operation" => "CreateProduct" } ], created_at: now - 1.minute, updated_at: now - 1.minute, finished_at: now - 1.minute
      )
    end

    it "waits with a lettered product whose lines are due, for the write too, and lets it through once they are written" do
      preview = own_dry_run(lettered)

      expect(check.refusal(lettered.reload, preview)).to have_attributes(
        code: "preparation_due",
        detail: "The step \"version_lines\" of its preparation is due: the run prepares it first, and creates no product without what the step writes."
      )
      expect(check.write_refusal(lettered, preview).code).to eq("preparation_due")
      expect(check.summary).to include("would_create" => 0, "waiting" => { "preparation_due" => 1 })
      expect(check.ids_with("preparation_due")).to eq([ lettered.id ])

      prepare(lettered)
      expect(check.refusal(lettered.reload, own_dry_run(lettered))).to be_nil
    end

    it "holds no product back that has no letter" do
      plain
      migrate

      expect(check.refusal(plain.reload, own_dry_run(plain))).to be_nil
      expect(check.summary["would_create"]).to eq(1)
    end

    it "names the reason on the pages that count them, and asks it last but for a side product's turn" do
      expect(described_class::LABELS.fetch("preparation_due")).to eq("its preparation is due")
      expect(described_class::CODES.last(2)).to eq(%w[preparation_due side_distance])
      expect(described_class.filters).to include("preparation_due")
      # Another reason comes first: the step's input is read only for a product nothing else holds back.
      preview = own_dry_run(lettered, status: "blocked", problems: [ { "code" => "sku_in_shop", "detail" => "…", "blocks" => true } ])
      expect_any_instance_of(Imports::Pipeline).not_to receive(:due_for_creation)

      expect(check.refusal(lettered.reload, preview).code).to eq("dry_run_blocked")
    end
  end
end
