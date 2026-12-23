require "rails_helper"
require "rake"

RSpec.describe "rake imports and pricing" do
  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  before do
    %w[imports:prepare imports:status imports:automate imports:fingerprints imports:lapse_proposals pricing:rates pricing:quote].each { |task| Rake::Task[task].reenable }
    seed_ai_prices
  end

  let(:supplier) { create(:fnc_supplier) }

  def listing(number, **attributes)
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer Statue #{number}", franchise: "Elden Ring", studio: "Studio #{number}",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", **attributes
    )
  end

  def invoke(task, env = {})
    output = StringIO.new
    original_stdout = $stdout
    env.each { |key, value| ENV[key] = value }
    $stdout = output
    Rake::Task[task].invoke
    output.string
  ensure
    $stdout = original_stdout
    env.each_key { |key| ENV.delete(key) }
  end

  describe "imports:automate" do
    let(:released) { { "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AUTOMATION_SINCE" => "2026-12-10" } }

    before { store_rate }

    it "does nothing while the stage is off, and says so" do
      listing(1, first_seen_at: Time.utc(2026, 12, 10, 12))

      expect(invoke("imports:automate", "IMPORT_AUTOMATION_SINCE" => "2026-12-10")).to eq("IMPORT_AUTOMATION is off: nothing was done.\n")
      expect([ ImportRun.count, PreparedProduct.count ]).to eq([ 0, 0 ])
    end

    it "says that a value that is not a stage of this version counts as off" do
      expect(invoke("imports:automate", "IMPORT_AUTOMATION" => "publish")).to eq(
        "IMPORT_AUTOMATION=publish is not a stage of this version (off, dry_run, drafts, activate): it counts as off. Nothing was done.\n"
      )
      expect(ImportRun.count).to eq(0)
    end

    it "reports the run it made, with what it says" do
      listing(1, first_seen_at: Time.utc(2026, 12, 10, 12))

      output = invoke("imports:automate", released.merge("DYNO" => "scheduler.4711"))

      run = ImportRun.sole
      expect(run).to have_attributes(trigger: "scheduler", status: "done")
      expect(output).to include(
        "Run #{run.id} (dry_run, scheduler): done after",
        "Prepared: new listings 1 (0 wait), taken up again 0 (0 wait), left to a person 0, failed 0; steps run 6.",
        "Model: 0 calls, 0.0000 USD.",
        "  - No model was asked: model work is switched off (IMPORT_AI_ENABLED). The steps that need a model wait for a later run."
      )
      expect(a_request(:any, //)).not_to have_been_made
    end

    # #28.
    it "reports the drafts of the stage drafts, and why its writes ended" do
      listing(1, first_seen_at: Time.utc(2026, 12, 10, 12))

      output = invoke("imports:automate", released.merge("IMPORT_AUTOMATION" => "drafts"))

      run = ImportRun.sole
      expect(run).to have_attributes(stage: "drafts", status: "done", write_stop: "shop_not_named")
      expect(output).to include(
        "Run #{run.id} (drafts, cli): done after",
        "Drafts: created 0, incomplete 0, failed 0, blocked 0; left to a person 0, waiting 0.",
        "The writes ended: IMPORT_AUTOMATION_SHOP does not name the configured shop (shop_not_named)."
      )
      expect(output).not_to include("Activations:")
      expect(a_request(:any, //)).not_to have_been_made
    end

    # #29.
    it "reports the activations of the stage activate, and why they ended" do
      listing(1, first_seen_at: Time.utc(2026, 12, 10, 12))

      output = invoke("imports:automate", released.merge("IMPORT_AUTOMATION" => "activate"))

      run = ImportRun.sole
      expect(run).to have_attributes(stage: "activate", status: "done", write_stop: "shop_not_named", activate_stop: "shop_not_named")
      expect(output).to include(
        "Run #{run.id} (activate, cli): done after",
        "Drafts: created 0, incomplete 0, failed 0, blocked 0; left to a person 0, waiting 0.",
        "Activations: done 0, incomplete 0, failed 0, blocked 0; nothing to send 0, left 0, waiting 0.",
        "The activations ended: IMPORT_AUTOMATION_SHOP does not name the configured shop (shop_not_named)."
      )
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "ends with an error status when the run failed, so that the scheduler's log shows it" do
      allow(Imports::Automation::Selection).to receive(:new).and_raise(ActiveRecord::StatementInvalid, "boom")
      output = StringIO.new
      original_stdout = $stdout
      $stdout = output

      expect { with_env(released) { Rake::Task["imports:automate"].invoke } }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      expect(output.string).to include("failed after", "The run broke off: ActiveRecord::StatementInvalid.")
    ensure
      $stdout = original_stdout
    end
  end

  describe "imports:prepare" do
    before { store_rate }

    it "prepares what needs no model and says that no model was asked" do
      first = listing(1)
      listing(2, original_title: "Elden Ring Messmer Action Figure")

      output = invoke("imports:prepare")

      expect(output).to include("Product", "State", "Open points", "Elden Ring Messmer Statue 1", "image_review: ai_disabled", "action_figure")
      expect(output).to include("States: 1 excluded, 1 waiting.", "No model was asked: IMPORT_AI_ENABLED is not set. Steps that need one are waiting.")
      expect(output).not_to include("waiting_for_")
      expect(PreparedProduct.find_by!(import_key: "fnc:#{first.external_id}").variants.sole.price_status).to eq("calculated")
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "asks no model with the switch alone: the key is missing" do
      listing(1)

      output = invoke("imports:prepare", "IMPORT_AI_ENABLED" => "true")

      expect(output).to include("No model was asked: OPENAI_API_KEY is not set.")
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "asks a model when the operator switched that on, and shows what is left for a person" do
      create(:franchise, name: "Elden Ring")
      listing(1)
      listing(2, franchise: "Hollow Knight")
      workspaces = fake_workspaces
      allow(Images::Workspace).to receive(:open) { |supplier, &block| workspaces.open(supplier, &block) }
      stub_openai_pipeline(
        "product_analysis" => lambda { |body|
          known = openai_text(body).include?("Hollow Knight") ? "Hollow Knight" : "Elden Ring"
          openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS.merge("franchise" => known)))
        },
        "franchise_resolution" => openai_http(openai_answer({ "match" => nil, "short_name" => "Hollow Knight", "confidence" => "high" }))
      )

      output = invoke("imports:prepare", "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY)

      expect(output).to include("Elden Ring - Messmer | 1:6 Resin Statue | by Studio 1", "franchise_unconfirmed", "States: 1 ready, 1 review.")
      expect(output).not_to include("No model was asked", "Model work stopped")
      expect(AiRequest.pluck(:run_key).uniq.sole).to match(/\Aprepare-\d{8}-\d{6}\z/)
    end

    it "takes the newest listings up to LIMIT, or the ones named in PRODUCTS" do
      old = listing(1, published_at: 2.days.ago)
      listing(2, published_at: 1.hour.ago)

      newest = invoke("imports:prepare", "LIMIT" => "1")
      Rake::Task["imports:prepare"].reenable
      named = invoke("imports:prepare", "PRODUCTS" => old.id.to_s)

      expect(newest).to include("Statue 2")
      expect(newest).not_to include("Statue 1")
      expect(named).to include("Statue 1")
      expect(named).not_to include("Statue 2")
    end

    it "says so when there is nothing to prepare" do
      create(:product, supplier: supplier)

      expect { invoke("imports:prepare") }.to raise_error(SystemExit).and output(/No extracted product was found/).to_stderr
    end

    it "writes nothing into the supplier data" do
      product = listing(1)
      before = [ product.reload.attributes, product.variants.map(&:attributes), product.images.map(&:attributes) ]

      expect { invoke("imports:prepare") }.not_to change(ProductChange, :count)

      expect([ product.reload.attributes, product.variants.map(&:attributes), product.images.map(&:attributes) ]).to eq(before)
    end
  end

  # #71: once after the deploy, for proposals whose cause came before it.
  describe "imports:lapse_proposals" do
    it "lapses the open proposals that no longer stand, says which and why, and changes nothing when run again" do
      old = closed_preorder(supplier: supplier)
      fresh = new_listing(supplier: supplier, hold: "paused")
      lapsing = SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product)
      standing = SuccessorCandidate.create!(prepared_product: closed_preorder(supplier: supplier, character: "Rellana"), successor: new_listing(supplier: supplier, character: "Rellana"))

      output = invoke("imports:lapse_proposals")

      expect(output).to eq(
        "Lapsed: proposal #{lapsing.id} (prepared product #{old.id}, new listing's prepared product #{fresh.id}): listing_paused, a person paused the new listing.\n" \
        "Lapsed: 1. Still open: 1. Left because a product is being worked on: 0.\n"
      )
      expect([ lapsing.reload.status, standing.reload.status ]).to eq(%w[lapsed open])
      expect(ImportDecision.where(action: "lapse_successor").pluck(:decided_by).uniq).to eq([ Imports::Successors::AUTOMATIC ])
      expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty

      Rake::Task["imports:lapse_proposals"].reenable
      expect { expect(invoke("imports:lapse_proposals")).to eq("Lapsed: 0. Still open: 1. Left because a product is being worked on: 0.\n") }
        .not_to change { [ ImportDecision.count, SuccessorCandidate.order(:id).map(&:attributes) ] }
    end
  end

  describe "imports:status" do
    it "shows where the prepared products stand and what they wait for" do
      store_rate
      listing(1)
      listing(2, original_title: "Elden Ring Messmer Action Figure")
      listing(3, images: 0)
      invoke("imports:prepare")

      output = invoke("imports:status")

      expect(output).to include("Prepared products: 3")
      expect(output).to match(/excluded\s+1/).and match(/waiting\s+2/)
      expect(output).to include("Steps that wait:").and match(/analysis\s+ai_disabled|image_review\s+ai_disabled\s+1/)
      expect(output).not_to include("waiting_for_")
    end

    it "shows why products need a person" do
      create(:prepared_product, state: "review", review_reasons: [ { "code" => "franchise_unconfirmed" }, { "code" => "copy_length" } ])
      create(:prepared_product, state: "review", review_reasons: [ { "code" => "franchise_unconfirmed" } ])

      output = invoke("imports:status")

      expect(output).to include("Why products need a person:")
      expect(output).to match(/franchise_unconfirmed\s+2\n\s+copy_length\s+1/)
    end

    it "is short when nothing was prepared yet" do
      expect(invoke("imports:status")).to eq("Prepared products: 0\n")
    end
  end

  describe "imports:fingerprints" do
    let(:cdn) { "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products" }

    before { stub_fnc_robots }

    # Approved photos of a product in the shop, served by the stand-in image host.
    def photos_in_shop(count)
      listing = create(:product, :published, supplier: supplier)
      prepared = create(:prepared_product, supplier_product: listing)
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{5000 + prepared.id}", origin: "existing", linked_by: "owner@example.com")
      Array.new(count) do |index|
        bytes = ImageFixtures.blocks(64, 48, seed: index + 1)
        image = create(:product_image, product: listing, position: index, original_url: "#{cdn}/#{listing.id}/#{index}/photo.png?c=2", sha256: Digest::SHA256.hexdigest(bytes))
        stub_request(:get, image.original_url).to_return(body: bytes, headers: { "Content-Type" => "image/png" })
        create(:prepared_image, prepared_product: prepared, product_image: image, position: index, sha256: image.sha256)
      end
    end

    it "makes as many fingerprints as it was told, and says where to go on" do
      first, second, third = photos_in_shop(3)

      output = invoke("imports:fingerprints", "LIMIT" => "2")

      expect(output).to eq(<<~TEXT)
        Made from the fetched file: 2. Taken from a row with the same file: 0.
        Left without one: gone at the supplier 0, changed since the review 0, unreadable 0, download failed 0.
        Last prepared image: #{second.id}. Go on with AFTER=#{second.id}.
        Photos after it that still have no fingerprint: 1.
      TEXT
      expect([ first, second, third ].map { |row| row.reload.visual_hash.present? }).to eq([ true, true, false ])

      Rake::Task["imports:fingerprints"].reenable
      expect(invoke("imports:fingerprints", "AFTER" => second.id.to_s)).to include("Made from the fetched file: 1.", "still have no fingerprint: 0.")
    end

    it "ends at a refusal of the image host with exit status 1, and asks it nothing more" do
      first, second, third = photos_in_shop(3)
      stub_request(:get, second.product_image.original_url).to_return(status: 403)

      expect { invoke("imports:fingerprints") }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
        .and output(/The image host refused access: .*The task ended there\./).to_stderr
      expect(a_request(:get, third.product_image.original_url)).not_to have_been_made
      expect([ first, second, third ].map { |row| row.reload.visual_hash.present? }).to eq([ true, false, false ])
    end

    it "says so when there is nothing to do" do
      expect(invoke("imports:fingerprints")).to include("No photo was dealt with.", "still have no fingerprint: 0.")
    end
  end

  describe "pricing:rates" do
    it "reads and stores the ECB's rate" do
      stub_request(:get, Pricing::EcbFeed::URL).to_return(status: 200, body: Rails.root.join("spec/fixtures/ecb/eurofxref-daily.xml").read, headers: { "Content-Type" => "text/xml" })

      expect(invoke("pricing:rates")).to eq("1 EUR = 1.0865 USD (ECB reference rate of 2026-12-07)\n")
      expect(ExchangeRate.sole).to have_attributes(rate: BigDecimal("1.0865"), rate_date: Date.new(2026, 12, 7), source: "ecb")
    end
  end

  describe "pricing:quote" do
    it "shows the calculation for a full price, with the price for each surcharge" do
      output = invoke("pricing:quote", "USD" => "609", "RATE" => "1.0865")

      expect(output).to include(
        "Full price at the supplier: 609.0 USD", "Rate: 1 EUR = 1.0865 USD (given)", "Shipping: 250 EUR", "Cost per item: 840.52 EUR",
        "Price: 1500, 1505, 1515, 1520 EUR, depending on the variant's surcharge (0, 5, 15, 20)"
      )
    end

    it "uses the stored ECB rate when none is given" do
      store_rate("1.0865", date: Date.new(2026, 12, 7))

      output = travel_to(Time.zone.local(2026, 12, 8, 9)) { invoke("pricing:quote", "USD" => "300") }

      expect(output).to include("Rate: 1 EUR = 1.0865 USD (ECB, 2026-12-07)", "Price: 820, 825, 835, 840 EUR")
    end

    it "says what happens below 50 USD and from 1000 USD on" do
      expect(invoke("pricing:quote", "USD" => "49.99", "RATE" => "1.0865")).to include("Below 50 USD: not imported.")
      Rake::Task["pricing:quote"].reenable
      expect(invoke("pricing:quote", "USD" => "1000", "RATE" => "1.0865")).to include("From 1000 USD on a person sets the price.")
    end

    it "refuses anything that is not a price, and estimates no rate" do
      expect { invoke("pricing:quote", "USD" => "about 600") }.to raise_error(SystemExit).and output(/Give the supplier's full price/).to_stderr
      Rake::Task["pricing:quote"].reenable
      expect { invoke("pricing:quote", "USD" => "600") }.to raise_error(SystemExit).and output(/No recent ECB rate is stored/).to_stderr
    end
  end
end
