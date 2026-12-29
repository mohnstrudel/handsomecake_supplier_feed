require "rails_helper"

# The statue comparison on the page "Shop inventory" (owner, 2026-12-29, on
# #165; docs/AI.md, "The statue comparison"): the page that says what a run
# costs and starts one, its stop, and what the lists say of the answers.
# Titles, studios and pictures are made up; no model is asked.
RSpec.describe "Admin shop inventory: the model", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:now) { Time.utc(2026, 12, 29, 10) }
  let(:walk) { catalogue_walks(supplier).last }
  let(:mira) { older_product(1, "Made-up Saga - Mira | 1:6 Resin Statue | by Nimbus Studio") }
  let!(:harbour) { listing(101, "Harbour Mira") }

  around do |example|
    travel_to(now) { with_env("OPENAI_API_KEY" => AiHelpers::TEST_API_KEY, "IMPORT_AI_ENABLED" => "true", **PictureHelpers::SHOP_ENV) { example.run } }
  end

  before do
    store_inventory([ [ mira, 5 ], [ older_product(2, "Made-up Saga - Tavi | 1:6 Resin Statue | by Nimbus Studio"), 0 ] ].map { |product, units| inventory_row(product.id[/\d+\z/].to_i, title: product.title, vendor: "Nimbus Studio", level: [ units, 5, 0 ]) }, at: 7.days.ago)
    [ 1, 2 ].each { |id| shop_picture(id, 1, seed: id) }
    sign_in_admin
  end

  def listing(id, name, **more)
    catalogue_card("【PRE-ORDER】Nimbus Studio 1:6 #{name}", id: id, walk: walk, button: "add_to_cart", thumbnail_url: card_picture_url(id), **more).tap { |card| card_picture(card, seed: id) }
  end

  def html = Nokogiri::HTML(response.body)
  def words(node) = node&.text&.squish
  def row(id) = html.at_css("tbody[data-product='#{id}']")
  def listed = html.css("tbody[data-product]").map { |body| body["data-product"].to_i }

  describe "the confirmation" do
    it "says how many questions there are, what they may cost and where the run ends, and asks nobody" do
      listing(102, "Winter Mira")
      listing(103, "Harbour Tavi")
      get admin_shop_inventory_model_path

      expect(words(html.at_css("#questions"))).to start_with("3, one for each product and listing beside it: 2 products, at most 6 listings each")
      expect(words(html.at_css("#estimate"))).to start_with("about 0.01 USD")
      expect(words(html.at_css("#ceiling"))).to include("before it costs more than 3.00 USD")
      expect(words(html.at_css("main"))).to include("first (2 questions)", "Today 0.00 USD of 3.00 USD used", "gpt-6.1-terra", "“Another statue” is only a hint")
      form = html.at_css("form[action='#{admin_shop_inventory_model_path}'][method='post']")
      expect(words(form)).to eq("Ask the model 3 questions")
      expect(enqueued_jobs).to be_empty
      expect(ModelComparisonRun.count).to eq(0)
    end

    it "offers no start where there is nothing to ask, model work is off or no key is set" do
      model_said(mira, harbour, "no")
      get admin_shop_inventory_model_path
      expect(html.at_css("#nothing")).to be_present
      expect(html.css("main form")).to be_empty

      ModelComparison.delete_all
      { "IMPORT_AI_ENABLED" => "Model work is switched off", "OPENAI_API_KEY" => "No model API key is set" }.each do |name, says|
        with_env(name => "") do
          get admin_shop_inventory_model_path
          expect(words(html.at_css("main"))).to include(says)
          expect(html.css("main form")).to be_empty
          post admin_shop_inventory_model_path
          expect(flash[:alert]).to include(says)
        end
        ENV[name] = { "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY }[name]
      end
      expect(ModelComparisonRun.where(state: "asking")).to be_empty
      expect(enqueued_jobs).to be_empty
    end
  end

  describe "a run" do
    it "is started once by the POST, for the person signed in, and stopped by the DELETE" do
      post admin_shop_inventory_model_path
      run = ModelComparisonRun.sole
      expect(run).to have_attributes(state: "asking", questions_count: 1, requested_by: AdminUser.sole.email)
      expect(enqueued_jobs.map { |job| [ job["job_class"], job["arguments"] ] }).to eq([ [ "ModelComparisonJob", [ run.id ] ] ])
      expect(response).to redirect_to(admin_shop_inventory_path(anchor: "model"))

      post admin_shop_inventory_model_path
      expect(flash[:alert]).to eq(Admin::InventoryModelController::UNDER_WAY)
      expect(enqueued_jobs.size).to eq(1)

      get admin_shop_inventory_path
      expect(words(html.at_css("#model-run"))).to include("0 of 1 question done", "estimated cost so far 0.00 USD")
      expect(html.at_css("#model a[href='#{admin_shop_inventory_model_path}']")).to be_nil
      expect(html.at_css("#model form input[name='_method']")["value"]).to eq("delete")

      delete admin_shop_inventory_model_path
      expect(run.reload).to have_attributes(state: "ended", stopped_by: AdminUser.sole.email)
      get admin_shop_inventory_path
      expect(words(html.at_css("#model"))).to include("It ended before every question was asked. Stopped by hand.", "See what a run would cost")
      delete admin_shop_inventory_model_path
      expect(flash[:alert]).to eq(Admin::InventoryModelController::NOT_RUNNING)
    end

    it "starts nothing where there is nothing to ask" do
      model_said(mira, harbour, "no")
      expect { post admin_shop_inventory_model_path }.not_to change(ModelComparisonRun, :count)
      expect(flash[:alert]).to eq(Admin::InventoryModelController::NOTHING)
    end
  end

  describe "still listed by the model" do
    before { model_said(mira, harbour) }

    it "says so with a badge, a sentence, the answer beside the listing, a link and a filter" do
      get admin_shop_inventory_path(tab: "still_listed")
      expect(words(row(1).at_css("[data-verdict]"))).to include("Still listed by the model", "A model compared the pictures and takes this listing for the same statue.", "The model can be wrong")
      expect(words(row(1).at_css("[data-cell='model']"))).to eq("The model takes it for the same statue (95 of 100 for the same statue).")
      expect(words(html.at_css("#found-by-model"))).to include("1 product found by the model", "please look through them")
      expect(html.at_css("#found-by-picture")).to be_nil

      get admin_shop_inventory_path(tab: "still_listed", found: "model")
      expect(listed).to eq([ 1 ])
      get admin_shop_inventory_path(tab: "still_listed", found: "picture")
      expect(listed).to be_empty
    end

    it "is marked under “Take in for the stock”, and not ticked" do
      get admin_shop_inventory_take_ins_path
      note = html.at_css("[data-cell='by-model']")
      expect(words(note)).to include("by the model", "Look at the listing before you tick it")
      expect(html.css("input[type='checkbox'][name^='take[']").none? { |box| box["checked"] }).to be(true)
    end
  end

  describe "another statue" do
    let(:differences) { [ { "aspect" => "pose", "detail" => "The left arm is raised." }, { "aspect" => "", "detail" => "Another <b>cape</b>." } ] }

    before { model_said(mira, harbour, "no", differences: differences) }

    it "is said beside the listing with the differences and both pictures, and nothing is chosen" do
      get admin_shop_inventory_path(tab: "not_clear")
      cell = row(1).at_css("[data-card='101'] [data-cell='model']")
      expect(words(cell)).to include("The model takes it for another statue (3 of 100 for the same statue):")
      expect(cell.css("li").map { |item| words(item) }).to eq([ "Pose: The left arm is raised.", "Other: Another <b>cape</b>." ])
      expect(cell.css("[data-cell='side-by-side'] img").map { |image| image["src"] }.uniq).to eq([ shop_picture_url("1-1"), card_picture_url(101) ])
      expect(row(1).css("input[type='radio'][checked]").map { |radio| radio["value"] }).to eq([ "" ])
      expect(words(row(1).at_css("[data-cell='others-by-model']"))).to include("It can be wrong, so nothing follows from it by itself")
    end

    it "is confirmed with one click, which is the person's word" do
      get admin_shop_inventory_path(tab: "not_clear")
      button = row(1).at_css("button[name='confirm']")
      expect([ button["form"], button["value"], button["type"] ]).to eq(%w[decisions 1 submit])
      # The Enter key sends a form's first button, which is another one.
      expect(html.at_css("#decisions button[type='submit']")["name"]).to be_nil
      expect(html.css("button[type='submit'][form='decisions'], #decisions button[type='submit']").first["name"]).to be_nil

      seen = row(1).at_css("input[name='seen[1]']")["value"]
      post admin_shop_inventory_decisions_path, params: { confirm: "1", choice: { "1" => "" }, seen: { "1" => seen }, tab: "not_clear" }
      expect(OlderProductDecision.sole).to have_attributes(kind: "none", shopify_product_id: mira.id, decided_by: AdminUser.sole.email)
      get admin_shop_inventory_path(tab: "no_longer_listed")
      expect(listed).to include(1)
    end

    it "is not saved where the page showed something else" do
      get admin_shop_inventory_path(tab: "not_clear")
      seen = row(1).at_css("input[name='seen[1]']")["value"]
      listing(102, "Winter Mira")
      post admin_shop_inventory_decisions_path, params: { confirm: "1", seen: { "1" => seen }, tab: "not_clear" }
      expect(OlderProductDecision.count).to eq(0)
      post admin_shop_inventory_decisions_path, params: { confirm: "1 or 2", seen: { "1" => seen }, tab: "not_clear" }
      expect(flash[:notice]).to eq(Admin::InventoryDecisionsController::NOTHING)
    end

    it "offers the click only where it says so of every listing, and has a filter for these" do
      get admin_shop_inventory_path(tab: "not_clear")
      expect(html.css("select[name='hint'] option").map { |option| words(option) }).to eq([ "All", "Each is another statue to the model (1)" ])
      get admin_shop_inventory_path(tab: "not_clear", hint: "model")
      expect(listed).to eq([ 1 ])

      model_said(mira, listing(102, "Winter Mira"), "unsure")
      get admin_shop_inventory_path(tab: "not_clear")
      expect(row(1).at_css("button[name='confirm']")).to be_nil
      expect(words(row(1).at_css("[data-card='102'] [data-cell='model']"))).to start_with("The model could not tell whether it is the same statue")
    end
  end

  it "says of a listing the model gave no answer about why, and of a yes with a difference what it is" do
    model_said(mira, harbour, result: "held_back")
    get admin_shop_inventory_path(tab: "not_clear")
    expect(words(row(1).at_css("[data-cell='model']"))).to eq("The model could not compare this listing: the content review did not approve the pictures.")
    expect(Admin::OlderProductsHelper::MODEL_NOTHING.keys).to match_array(ModelComparison::RESULTS - [ "answered" ])

    ModelComparison.delete_all
    model_said(mira, harbour, differences: [ { "aspect" => "base", "detail" => "A taller base." } ])
    get admin_shop_inventory_path(tab: "not_clear")
    expect(words(row(1).at_css("[data-cell='model']"))).to include("for the same statue (95 of 100 for the same statue), but names a difference: Base: A taller base.")
  end
end
