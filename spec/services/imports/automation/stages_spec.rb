require "rails_helper"

# The stages of the scheduled run (owner, 2026-12-17, #29: a fourth stage,
# activate, which does what drafts does and activates). Each stage names
# what it includes: there is no "or higher", and code tells a stage from
# another by the two lists of FeedSettings alone. Against the stand-in shop
# only.
RSpec.describe "The stages of the scheduled run" do
  describe "where a stage is told apart" do
    literal = /["'](?:dry_run|drafts|activate)["']/

    # A place added later that asks stage == "drafts" fails here. A
    # comparison with "off", the one value that means nothing, is allowed;
    # a wording per stage (the case of Registry::EFFECTS, the panel's hash)
    # is no comparison, and the request examples below check those.
    it "compares a stage with a literal in no file but app/lib/feed_settings.rb" do
      relative = ->(file) { Pathname(file).relative_path_from(Rails.root).to_s }
      comparisons = [
        /stage\b["'\]\)]*\s*[!=]=\s*#{literal}/,
        /#{literal}\s*[!=]=\s*[\w@&.\[\]"']*stage\b/,
        /%w\[[^\]]*\b(?:dry_run|drafts|activate)\b[^\]]*\]\s*\.\s*include\?\([^)]*stage/,
        /\[[^\]]*#{literal}[^\]]*\]\s*\.\s*include\?\([^)]*stage/,
        /stage\b["'\]\)]*\s*\.\s*in\?\(/
      ]
      found = Dir[Rails.root.join("{app,lib,config}/**/*.{rb,rake,erb,yml}")].flat_map do |file|
        File.readlines(file).each_with_index.filter_map do |line, index|
          "#{relative.call(file)}:#{index + 1}: #{line.strip}" if comparisons.any? { |pattern| line.match?(pattern) }
        end
      end

      expect(found).to eq([])
      expect(File.read(Rails.root.join("app/lib/feed_settings.rb"))).to include(
        "IMPORT_AUTOMATION_DRAFT_STAGES = %w[drafts activate].freeze", "IMPORT_AUTOMATION_ACTIVATE_STAGES = %w[activate].freeze"
      )
    end
  end

  describe "what each stage includes" do
    # stage => [the stage read, creates drafts, activates, keeps the stock with its switch on, a run may be recorded in it]
    table = {
      "off" => [ "off", false, false, false, false ],
      "dry_run" => [ "dry_run", false, false, true, true ],
      "drafts" => [ "drafts", true, false, true, true ],
      "activate" => [ "activate", true, true, true, true ],
      "publish" => [ "off", false, false, false, false ],
      nil => [ "off", false, false, false, false ]
    }

    table.each do |value, (stage, drafts, activates, stock, recorded)|
      it "is #{stage} for #{value.inspect}: drafts #{drafts}, activates #{activates}, the stock #{stock}, a run #{recorded ? 'recorded' : 'not recorded'}" do
        with_env("IMPORT_AUTOMATION" => value, "IMPORT_AUTOMATION_STOCK" => "true") do
          expect(FeedSettings.import_automation_stage).to eq(stage)
          expect(FeedSettings.import_automation_creates_drafts?).to be(drafts)
          expect(FeedSettings.import_automation_activates?).to be(activates)
          expect(FeedSettings.import_automation_keeps_stock?).to be(stock)
        end

        run = ImportRun.new(stage: value, status: "running", trigger: "cli", started_at: Time.current, batch_limit: 1)
        expect(run.valid?).to be(recorded)
        expect([ run.creates_drafts?, run.activates? ]).to eq([ drafts && recorded, activates && recorded ])

        stored = ImportRun.create!(stage: "dry_run", status: "running", trigger: "cli", started_at: Time.current, batch_limit: 1)
        accepted = begin
          ImportRun.transaction(requires_new: true) { stored.update_columns(stage: value) }
          true
        rescue ActiveRecord::StatementInvalid, ActiveRecord::NotNullViolation
          false
        end
        expect(accepted).to be(recorded)
      end
    end

    it "gives each stage a sentence of its own on the confirmation page, and activate not the sentence of off" do
      effect = FeedSettings::Registry::EFFECTS.fetch("IMPORT_AUTOMATION")
      sentences = FeedSettings::IMPORT_AUTOMATION_STAGES.to_h { |stage| [ stage, effect.call(stage) ] }

      expect(sentences.values.uniq.size).to eq(FeedSettings::IMPORT_AUTOMATION_STAGES.size)
      expect(sentences["activate"]).to include("activates the drafts it created itself", "customers see them", "set the stage back to drafts before rolling back")
      expect(sentences["drafts"]).to include("it activates nothing")
      expect(effect.call("publish")).to eq(sentences["off"])
    end
  end

  # Against the stand-in shop, with no draft old enough to activate: a run
  # in activate sends what the same run sends in drafts, request for
  # request, creates the same draft and records the same counts.
  describe "activate is drafts wherever drafts are concerned" do
    let(:supplier) { create(:fnc_supplier) }
    let(:released) do
      { "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SINCE" => "2026-12-10",
        "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY,
        "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN }
    end

    attr_reader :shop

    before do
      seed_ai_prices
      store_rate
      create(:franchise, name: "Elden Ring")
      characters = %w[Messmer Malenia Radahn]
      stub_openai_pipeline("product_analysis" => lambda do |body|
        number = openai_text(body)[/Statue (\d+)/, 1].to_i
        openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("characters" => [ { "name" => characters.fetch(number), "confidence" => "high" } ])))
      end)
      @shop = WritableShop.new(self)
      (1..2).each do |number|
        shop.entries << { "id" => "gid://shopify/Metaobject/#{2100 + number}", "handle" => "studio-#{number}", "displayName" => "Studio #{number}", "type" => "vendor_manufacturer" }
      end
      Shopify::ReferenceSync.call(client: shopify_client)
      shopify_requests.clear
    end

    def listing(number)
      supplier_listing(
        supplier: supplier, original_title: "Elden Ring Statue #{number}", franchise: "Elden Ring", studio: "Studio #{number}",
        release_date: Date.new(2027, 6, 30), release_date_precision: "day", first_seen_at: Time.utc(2026, 12, 9, 23) + number.hours, availability: "in_stock"
      )
    end

    # One run in the stage, and what it sent: the operation of every request, and the writing clients it built.
    def run_in(stage)
      shopify_requests.clear
      writing = 0
      allow(Shopify::Client).to receive(:new).and_wrap_original do |original, **options|
        writing += 1 if options[:allow_mutations]
        original.call(**options)
      end
      run = with_env(released.merge("IMPORT_AUTOMATION" => stage)) { Imports::Automation::Run.new(workspaces: import_workspaces).call.run }
      [ run, shopify_operations, writing ]
    end

    it "sends the same requests, creates the same draft and counts the same, and activates nothing young" do
      listing(1)
      in_drafts, sent_in_drafts, writing_in_drafts = run_in("drafts")
      first = ScheduledDraft.sole
      # The first draft keeps out of the second run: paused, it gets no dry run and no look.
      first.prepared_product.update_columns(hold: "paused")

      listing(2)
      in_activate, sent_in_activate, writing_in_activate = run_in("activate")

      expect(in_drafts).to have_attributes(stage: "drafts", status: "done", write_stop: nil, activate_stop: nil)
      expect(in_activate).to have_attributes(stage: "activate", status: "done", write_stop: nil, activate_stop: nil)
      expect(sent_in_activate).to eq(sent_in_drafts)
      expect(sent_in_drafts).to include("CreateProduct")
      expect([ writing_in_drafts, writing_in_activate ]).to eq([ 1, 1 ])
      # The model's answers of the first run are cached for the second: its calls are no part of the stage.
      expect(in_activate.counts.except("ai_requests")).to eq(in_drafts.counts.except("ai_requests"))
      expect(in_activate.counts.slice(*ImportRun::ACTIVATIONS, "activations_nothing", "activations_left")).to all(satisfy { |_name, count| count.zero? })
      expect(ScheduledDraft.order(:id).pluck(:status)).to eq(%w[done done])
      expect(ScheduledActivation.count).to eq(0)
      expect(shop.products.values.map { |product| product["status"] }).to eq(%w[DRAFT DRAFT])
    end
  end
end

# Every stage has its words in the admin interface: the panel on
# /admin/imports and the page of the scheduled runs render in each.
RSpec.describe "The stages of the scheduled run in the admin interface", type: :request do
  before { sign_in_admin }

  def page = Nokogiri::HTML(response.body)

  FeedSettings::IMPORT_AUTOMATION_STAGES.each do |stage|
    it "renders the panel and the page of the runs in the stage #{stage}" do
      words = { "off" => "Off", "dry_run" => "Prepares and makes dry runs", "drafts" => "Prepares, makes dry runs and creates drafts",
                "activate" => "Prepares, makes dry runs, creates drafts and activates them" }

      with_env("IMPORT_AUTOMATION" => stage) { get admin_imports_path }
      expect(response).to have_http_status(:ok)
      expect(page.at_css("#automation").text.squish).to include("#{words.fetch(stage)} IMPORT_AUTOMATION=#{stage}")

      with_env("IMPORT_AUTOMATION" => stage) { get admin_import_runs_path }
      expect(response).to have_http_status(:ok)
      expect(page.text.squish).to include("now #{stage}")
    end
  end
end
