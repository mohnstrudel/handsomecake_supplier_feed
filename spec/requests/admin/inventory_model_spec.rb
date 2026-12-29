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
  let(:mira) { older_product(1, "Made-up Saga - Mira Orn | 1:6 Resin Statue | by Nimbus Studio") }
  let!(:harbour) { listing(101, "Mira") }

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
      expect(words(html.at_css("#ceiling"))).to eq("3.00 USD for all runs together: 0.00 USD spent so far, 3.00 USD left. The run ends by itself before it costs more")
      expect(words(html.at_css("#today"))).to start_with("3.00 USD left of 3.00 USD, shared with the scheduled run. When it is used up, the run ends")
      expect(words(html.at_css("main"))).to include("first (2 questions)", "0.00 USD of 30.00 USD used", "gpt-6.1-terra", "“Another statue” is only a hint")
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

  describe "the ceiling of all runs together" do
    def spent(amount, at: 2.days.ago)
      AiRequest.create!(provider: "openai", model: "a", purpose: "content_review", prompt_version: "1", fingerprint: "a" * 64, run_key: ModelComparisonRun::KEY, started_at: at, status: "succeeded", cost_basis: "usage", reserved_cost: 0, estimated_cost: amount)
    end

    it "leaves the next run what the runs before it left, and says so where that is less than the estimate" do
      spent("2.9")
      get admin_shop_inventory_model_path
      expect(words(html.at_css("#ceiling"))).to include("2.90 USD spent so far, 0.10 USD left")
      expect(words(html.at_css("#ceiling"))).not_to include("less than the estimate")
      stub_const("OlderProducts::ModelQuestions::PAIR_COST", BigDecimal("0.2"))
      get admin_shop_inventory_model_path
      expect(words(html.at_css("#ceiling"))).to include("less than the estimate")
      expect(words(html.at_css("#today"))).not_to include("less than the estimate")
      expect { post admin_shop_inventory_model_path }.to change(ModelComparisonRun, :count).by(1)
    end

    it "says what today's budget has left, whoever used it" do
      spent("2.9999", at: Time.current).update_columns(run_key: "scheduled")
      get admin_shop_inventory_model_path
      expect(words(html.at_css("#today"))).to start_with("0.00 USD left of 3.00 USD, shared with the scheduled run. That is less than the estimate")
      expect(words(html.at_css("#ceiling"))).to include("0.00 USD spent so far, 3.00 USD left")
    end

    it "offers no run once it is used up, and says why" do
      spent("2.98")
      get admin_shop_inventory_path
      expect(words(html.at_css("#model-used-up"))).to eq(Admin::InventoryModelController::USED_UP)
      expect(html.at_css("#model a[href='#{admin_shop_inventory_model_path}']")).to be_nil
      get admin_shop_inventory_model_path
      expect(words(html.at_css("main"))).to include(Admin::InventoryModelController::USED_UP)
      expect(html.css("main form")).to be_empty
      expect { post admin_shop_inventory_model_path }.not_to change(ModelComparisonRun, :count)
      expect(flash[:alert]).to eq(Admin::InventoryModelController::USED_UP)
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
      expect(words(html.at_css("#model-run"))).to include("0 of 1 question done")
      expect(words(html.at_css("#model-spent"))).to eq("Cost: 0.00 USD of 3.00 USD spent by all runs together, as estimated.")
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

    it "can be overruled: the supplier no longer lists it, which says what follows, and is taken back" do
      listing(102, "Winter Mira").tap { |winter| model_said(mira, winter, "no") }
      get admin_shop_inventory_path(tab: "still_listed")
      choice = row(1).at_css("input[value='none']")
      expect([ words(choice.parent), choice["checked"] ]).to eq([ "It is none of these: the supplier no longer lists it", nil ])
      expect(words(row(1).at_css("[data-cell='none-means']"))).to eq(Admin::OlderProductsHelper::NONE_MEANS)
      expect(words(row(1).at_css("[data-cell='beside']"))).to start_with("1 other listing may be similar")

      decide = lambda do |tab, said|
        get admin_shop_inventory_path(tab: tab)
        post admin_shop_inventory_decisions_path, params: { choice: { "1" => said }, seen: { "1" => row(1).at_css("input[name='seen[1]']")["value"] } }
      end
      decide.call("still_listed", "none")
      expect(OlderProductDecision.sole.candidates.map { |card| card["id"] }).to match_array(%w[101 102])
      get admin_shop_inventory_path(tab: "no_longer_listed")
      expect(listed).to include(1)
      # What the sentence says of the stock file.
      list = Admin::InventoryList.new({})
      expect(list.comparison[mira.id]).to have_attributes(klass: "no_longer_listed", by: "person")
      decide.call("no_longer_listed", "take_back")
      get admin_shop_inventory_path(tab: "still_listed")
      expect(listed).to eq([ 1 ])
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

    it "is counted: confirmed, and decided otherwise, by what a person said last where the page had the hint" do
      hints = -> { get(admin_shop_inventory_path) && words(html.at_css("#model-hints")) }
      expect(hints.call).to be_nil
      decide = lambda do |choice|
        get admin_shop_inventory_path(tab: choice == "take_back" ? "no_longer_listed" : "not_clear")
        post admin_shop_inventory_decisions_path, params: { choice: { "1" => choice }, seen: { "1" => row(1).at_css("input[name='seen[1]']")["value"] } }
      end
      decide.call("none")
      expect(hints.call).to eq("“Another statue”: confirmed by a person for 1 product, decided otherwise for 0.")
      decide.call("take_back")
      expect(hints.call).to be_nil
      decide.call("card:101")
      expect(hints.call).to eq("“Another statue”: confirmed by a person for 0 products, decided otherwise for 1 (one of the listings chosen: 1, left out: 0).")
    end

    it "is not counted where the page had no such hint" do
      model_said(mira, listing(102, "Winter Mira"), "unsure")
      get admin_shop_inventory_path(tab: "not_clear")
      post admin_shop_inventory_decisions_path, params: { choice: { "1" => "none" }, seen: { "1" => row(1).at_css("input[name='seen[1]']")["value"] } }
      expect(OlderProductDecision.sole.candidates).to all(match("id" => a_kind_of(String), "title" => a_kind_of(String)))
      expect(OlderProductDecision.after_hint).to eq({})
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

  it "says beside a listing that settled the product which words of its name the listing lacks" do
    model_said(mira, harbour)
    # Beside the one that counts alone, not beside its pre-order as well.
    stock = listing(102, "Mira").tap { |row| row.update!(title: harbour.title.sub("PRE-ORDER", "IN-STOCK")) }
    model_said(mira, stock)
    get admin_shop_inventory_path(tab: "still_listed")
    expect(words(row(1).at_css("[data-card='102'] [data-cell='name-beyond']"))).to start_with("Your title also says “orn”, and the listing does not.")
    expect(row(1).at_css("[data-card='101']")).to be_present
    expect(row(1).at_css("[data-card='101'] [data-cell='name-beyond']")).to be_nil
    # Not beside one that is open: there the whole title is a person's to compare.
    ModelComparison.delete_all
    get admin_shop_inventory_path(tab: "not_clear")
    expect(row(1).at_css("[data-cell='name-beyond']")).to be_nil
    # Nor beside one a person chose.
    OlderProductDecision.create!(shopify_product_id: mira.id, product_title: mira.title, vendor: mira.vendor, kind: "card", supplier: harbour.supplier, card_external_id: "102", card_title: stock.title, candidates: [ harbour, stock ].map { |card| { "id" => card.external_id, "title" => card.title } }, decided_by: "anna@example.com")
    get admin_shop_inventory_path(tab: "still_listed")
    expect(row(1).at_css("[data-card='102']")).to be_present
    expect(row(1).at_css("[data-cell='name-beyond']")).to be_nil
  end

  it "says why a sure yes does not count where one title has a word the other has not" do
    model_said(mira, listing(102, "Harbour Mira Spring"))
    model_said(mira, listing(103, "Winter Mira"), "no")
    get admin_shop_inventory_path(tab: "not_clear")
    expect(words(row(1).at_css("[data-card='102'] [data-cell='one-sided']"))).to start_with("But “harbour” and “spring” stand in one of the two titles only")
    expect(row(1).at_css("[data-card='103'] [data-cell='one-sided']")).to be_nil
  end

  describe "a picture the content review held back" do
    before do
      [ 2, 3, 4 ].each { |place| shop_picture(1, place, seed: 10 + place) }
      model_said(mira, harbour, "no", differences: [ { "aspect" => "pose", "detail" => "Another pose." } ], shown_pictures: [ shop_picture_url("1-2"), shop_picture_url("1-3") ])
      HeldBackPicture.create!(url: shop_picture_url("1-1"), status: "manual_review")
    end

    def pictures(node) = node.css("img").map { |image| image["src"] }.uniq

    it "is a tile with its status in every place of the page, and stands beside no difference: only what was sent does" do
      get admin_shop_inventory_path(tab: "not_clear")
      expect(html.css("img").map { |image| image["src"] }).not_to include(shop_picture_url("1-1"))
      expect(pictures(row(1).at_css("[data-cell='side-by-side']"))).to eq([ shop_picture_url("1-2"), shop_picture_url("1-3"), card_picture_url(101) ])
      expect(row(1).css("[data-cell='side-by-side'] button").map { |button| button["data-compare-own-param"] }).to eq(%w[1 2 1])
      expect(row(1).css("[data-held-back='manual_review']").map { |tile| words(tile) }.uniq).to eq([ "Not approved by the content review" ])
      expect(row(1).css("[data-held-back]").size).to eq(2)
      expect(row(1).css("[data-held-back] button, button [data-held-back]")).to be_empty

      HeldBackPicture.create!(url: card_picture_url(101), status: "excluded")
      get admin_shop_inventory_path(tab: "not_clear")
      expect(html.css("img").map { |image| image["src"] }).not_to include(card_picture_url(101))
      expect(row(1).css("[data-held-back='excluded']").map { |tile| words(tile) }.uniq).to eq([ "Held back by the content review" ])
    end

    it "is said of the product under every tab, with a filter, and decides nothing" do
      HeldBackPicture.create!(url: shop_picture_url("1-3"), status: "excluded")
      # Of a listing, and of a product the reading does not have: not among them.
      HeldBackPicture.create!(url: card_picture_url(101), status: "excluded")
      HeldBackPicture.create!(url: shop_picture(9, 1, seed: 9).url, status: "excluded")
      before = Admin::InventoryList.new({}).comparison[mira.id].signature
      get admin_shop_inventory_path
      expect(words(row(1).at_css("[data-cell='held-back']"))).to start_with("The content review of the app did not approve your 1st and 3rd pictures, so they are not shown here").and end_with("Please look at the pictures of this product in your shop.")
      expect(row(2).at_css("[data-cell='held-back']")).to be_nil
      expect(words(html.at_css("#model-held-back"))).to include("a picture of 1 product.")
      expect(html.css("select[name='review'] option").map { |option| words(option) }).to eq([ "All", "Held back a picture (1)" ])
      get admin_shop_inventory_path(review: "held_back")
      expect(listed).to eq([ 1 ])
      expect(words(html.at_css(".list-chips"))).to include("Content review", "Held back a picture")
      HeldBackPicture.delete_all
      expect(Admin::InventoryList.new({}).comparison[mira.id].signature).to eq(before)
      get admin_shop_inventory_path
      expect(html.at_css("select[name='review']")).to be_nil
      expect(html.at_css("#model-held-back")).to be_nil
    end
  end

  it "says how many products got no answer in the last run, and why" do
    run = ModelComparisonRun.create!(requested_by: "anna@example.com", questions_count: 9, state: "complete", finished_at: Time.current, failures: { "a" => "question", "b" => "no_answer", "c" => "question" })
    get admin_shop_inventory_path
    expect(words(html.at_css("#model-without"))).to eq("3 products have questions without an answer: 2 because the model's API did not answer the question and 1 because a server did not answer. The next run asks about them again, after all others.")
    run.update!(failures: {})
    get admin_shop_inventory_path
    expect(html.at_css("#model-without")).to be_nil
    # While it runs, some of them are tried again.
    run.update!(failures: { "a" => "no_answer" }, state: "asking", finished_at: nil)
    get admin_shop_inventory_path
    expect(html.at_css("#model-without")).to be_nil
    expect(Admin::OlderProductsHelper::MODEL_WITHOUT.keys).to eq(ModelComparisonRun::FAILURES)
    expect(Admin::OlderProductsHelper::HELD_BACK.keys).to match_array(HeldBackPicture::STATUSES)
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
