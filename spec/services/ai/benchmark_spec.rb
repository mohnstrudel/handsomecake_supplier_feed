require "rails_helper"

RSpec.describe Ai::Benchmark do
  let(:supplier) { create(:fnc_supplier) }
  let(:workspaces) { fake_workspaces }
  let(:client) { Ai::Client.new(provider: Ai::Providers::OpenAi.new(api_key: AiHelpers::TEST_API_KEY), run_key: "benchmark-1", run_limit: max_cost) }
  let(:max_cost) { BigDecimal("5") }
  let(:models) { Ai::Benchmark::Models.new(vision: "gpt-6-luna", content: "gpt-6-luna", classification: "gpt-6-luna", fallback: "gpt-6.1-terra") }

  def product_with_images(count, **attributes)
    create(:product, :published, supplier: supplier, **attributes).tap do |product|
      count.times { |index| create(:product_image, product: product, position: index) }
    end
  end

  def benchmark(products, known_franchises: [ "One Piece" ], **options)
    Ai::Benchmark.new(
      products: products, run_key: "benchmark-1", max_cost: max_cost, models: models, known_franchises: known_franchises,
      client: client, workspaces: workspaces, **options
    )
  end

  describe ".products" do
    it "takes published products that have images, newest first, up to the limit" do
      older = product_with_images(1, published_at: 3.days.ago)
      newer = product_with_images(2, published_at: 1.day.ago)
      create(:product, :published, supplier: supplier)
      product_with_images(1, published_at: nil, extraction_status: "pending")
      product_with_images(1, delisted_at: 1.hour.ago)

      expect(described_class.products(limit: 20)).to eq([ newer, older ])
      expect(described_class.products(limit: 1)).to eq([ newer ])
      expect(described_class.products(limit: 20, ids: [ older.id.to_s ])).to eq([ older ])
    end
  end

  # Owner, 2026-12-10 (#42): the model chosen for the descriptions writes their translations too, in the benchmark as in the import.
  describe "the models of the settings" do
    before { seed_ai_prices }

    it "take the model of the descriptions as the import does, and the other models as configured" do
      expect(Ai::Benchmark::Models.from_settings).to have_attributes(vision: "gpt-6-luna", content: "gpt-6-luna", classification: "gpt-6-luna")

      DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(model: "gpt-6.1-terra", action: "saved", saved_by: "owner@example.com"))

      expect(Ai::Benchmark::Models.from_settings).to have_attributes(vision: "gpt-6-luna", content: "gpt-6.1-terra", classification: "gpt-6-luna")
    end
  end

  describe "#plan" do
    before { seed_ai_prices }

    it "estimates calls, tokens and cost without sending or writing anything" do
      products = [ product_with_images(3), product_with_images(12) ]
      counts = -> { [ AiRequest.count, AiResult.count, ImageReview.count, ProductImage.where.not(sha256: nil).count ] }
      before = counts.call

      plan = benchmark(products).plan

      expect(counts.call).to eq(before)
      expect(workspaces.opened).to be_empty
      expect(a_request(:any, //)).not_to have_been_made
      small, large = plan["products"]
      # One sheet, one assumed closer look, analysis, franchise, description, translations.
      expect(small).to include("product_id" => products[0].id, "images" => 3, "images_to_review" => 3, "calls" => 6, "images_to_download" => 3)
      # Two sheets (9 + 3) and two assumed closer looks.
      expect(large).to include("images" => 12, "calls" => 8, "images_to_download" => 12)
      expect(BigDecimal(small["expected_cost_usd"])).to be_between(BigDecimal("0.001"), BigDecimal("0.01"))
      expect(BigDecimal(small["ceiling_cost_usd"])).to be > BigDecimal(small["expected_cost_usd"])
      expect(plan["totals"]).to include("products" => 2, "images" => 15, "calls" => 14)
      expect(BigDecimal(plan["totals"]["expected_cost_usd"])).to eq(BigDecimal(small["expected_cost_usd"]) + BigDecimal(large["expected_cost_usd"]))
      expect(plan["unpriced_models"]).to be_empty
    end

    it "plans no review for images that were reviewed before" do
      product = product_with_images(2)
      product.images.each_with_index do |image, index|
        sha256 = Digest::SHA256.hexdigest("file #{index}")
        image.update_columns(sha256: sha256)
        ImageReview.create!(sha256: sha256, provider: "openai", model: "gpt-6-luna", prompt_version: Ai::Prompts::ContentReview::VERSION,
                            rules_version: Ai::ContentRules::VERSION, status: "approved", basis: "contact_sheet")
      end

      row = benchmark([ product.reload ]).plan["products"].sole

      expect(row).to include("images_to_review" => 0, "calls" => 4)
    end

    # Owner, 2026-12-11 (#44): the model that writes the description may see the product's photos.
    it "counts the photos of a description where the text in use shows them: those the analysis is shown, fetched with its own" do
      products = [ product_with_images(3), product_with_images(12) ]
      without = benchmark(products).plan["products"]
      showing = Ai::Prompts::ProductCopy::BUILT_IN.with(photos_in_data: true)
      DescriptionInstruction.create!(showing.to_h.merge(action: "saved", saved_by: "owner@example.com"))

      with = benchmark(products).plan["products"]

      paragraph = Ai::Estimate.text_tokens(showing.instructions) - Ai::Estimate.text_tokens(Ai::Prompts::ProductCopy::BUILT_IN.instructions)
      photo = Ai::Estimate.image_tokens(width: 768, height: 768)
      expect(photo).to eq(692)
      expect(with.zip(without).map { |row, before| row["input_tokens"] - before["input_tokens"] }).to eq([ (3 * photo) + paragraph, (5 * photo) + paragraph ])
      expect(with.map { |row| row.slice("calls", "images_to_download", "output_tokens") }).to eq(without.map { |row| row.slice("calls", "images_to_download", "output_tokens") })
      with.zip(without).each { |row, before| expect(BigDecimal(row["expected_cost_usd"])).to be > BigDecimal(before["expected_cost_usd"]) }
      expect(a_request(:any, //)).not_to have_been_made
    end

    it "says so when a model has no price, instead of guessing a cost" do
      AiModelPrice.where(model: "gpt-6-luna").delete_all

      plan = benchmark([ product_with_images(2) ]).plan

      expect(plan["unpriced_models"]).to eq([ "gpt-6-luna" ])
      expect(plan["products"].sole).to include("expected_cost_usd" => nil, "ceiling_cost_usd" => nil)
      expect(plan["totals"]).to include("expected_cost_usd" => nil)
      expect(Ai::BenchmarkReport.plan_text(plan)).to include("Expected cost: unknown", "No price is known for: gpt-6-luna")
    end
  end

  describe "#run" do
    before { seed_ai_prices }

    let(:products) { [ product_with_images(3, original_title: "Messmer"), product_with_images(1, original_title: "Luffy") ] }

    it "does the model work for every product and reports what it cost" do
      stub_openai_pipeline

      result = benchmark(products).run

      first = result["first_pass"]
      expect(first["products"].map { |row| row["product_id"] }).to eq(products.map(&:id))
      expect(first["products"].first).to include(
        "images" => 3, "downloads" => 3, "review" => { "approved" => 3, "manual_review" => 0, "excluded" => 0 },
        "analysis" => AiHelpers::SAMPLE_ANALYSIS, "franchise" => { "name" => "Elden Ring", "source" => "proposed", "confidence" => "high" },
        "translations" => AiHelpers::SAMPLE_TRANSLATION, "translations_incomplete" => []
      )
      expect(first["products"].first["copy"]).to include("heading" => "Messmer the Impaler", "word_count" => 60, "within_length" => true)
      expect(first["products"].first["images_reviewed"].first).to include("status" => "approved", "basis" => "contact_sheet", "source" => "model")
      # Per product: review, analysis, franchise, description, translations; 1,200 input and 300 output tokens each.
      expect(first["products"].first["cost"]).to include("paid_calls" => 5, "cached_calls" => 0, "input_tokens" => 6_000, "output_tokens" => 1_500, "cost_usd" => "0.001350")
      # The stand-in model writes the same description for both products, so
      # the second product's translation is the same question: not paid again.
      expect(first["products"].last["cost"]).to include("paid_calls" => 4, "cached_calls" => 1, "cost_usd" => "0.001080")
      expect(first["cost"]).to include("paid_calls" => 9, "cached_calls" => 1, "cost_usd" => "0.002430")
      expect(first["by_purpose"]["content_review"]).to include("paid_calls" => 2)
      expect(first["by_purpose"]["translation"]).to include("paid_calls" => 1, "cached_calls" => 1, "cost_usd" => "0.000270")
      expect(result["summary"]).to include("products_finished" => 2, "products_failed" => 0, "stopped" => nil, "total_cost_usd" => "0.002430", "images" => 4)
      expect(result["summary"]["cost_per_product_usd"]).to eq("average" => "0.001215", "lowest" => "0.001080", "highest" => "0.001350")
      expect(result).to include("run_key" => "benchmark-1", "rules_version" => Ai::ContentRules::VERSION)
      expect(result["prompt_versions"].keys).to match_array(described_class::PURPOSES)
    end

    it "finds everything in the caches on the second pass: no paid call, no download" do
      stub_openai_pipeline

      result = benchmark(products).run

      expect(result["second_pass"]["cost"]).to include("paid_calls" => 0, "cost_usd" => "0.000000")
      expect(result["summary"]["second_pass"]).to eq("paid_calls" => 0, "cached_calls" => 8, "downloads" => 0, "cost_usd" => "0.000000")
      expect(openai_requests.size).to eq(9)
      expect(AiRequest.paid.sum(:estimated_cost)).to eq(BigDecimal("0.00243"))
    end

    it "writes the descriptions with the text in use, taken once for both passes, and reports its version" do
      stub_openai_pipeline
      wording = Ai::Prompts::ProductCopy::BUILT_IN.with(audience: "for collectors who know every edition.")
      DescriptionInstruction.create!(wording.to_h.merge(action: "saved", saved_by: "owner@example.com"))
      run = benchmark(products)
      DescriptionInstruction.create!(action: "built_in", saved_by: "owner@example.com")

      result = run.run

      copies = openai_requests.select { |body| openai_schema(body) == "product_copy" }
      expect(copies.map { |body| body["instructions"] }.uniq).to eq([ wording.instructions ])
      expect(result["prompt_versions"]["product_copy"]).to eq(wording.version)
      expect(result["summary"]["second_pass"]).to include("paid_calls" => 0)
    end

    it "adds the material to the data where the text in use says so, named as the preparation names it" do
      stub_openai_pipeline
      products.first.update!(material: "PVC")
      DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(material_in_data: true, action: "saved", saved_by: "owner@example.com"))

      benchmark(products).run

      copies = openai_requests.select { |body| openai_schema(body) == "product_copy" }.map { |body| openai_text(body) }
      expect(copies.map { |text| text[/^Supplier's title: .*$/] + " / " + text[/^Material: .*$/].to_s }).to eq([ "Supplier's title: Messmer / Material: PVC", "Supplier's title: Luffy / Material: Resin" ])
      expect(copies.first).to include("Studio: #{products.first.studio}\nMaterial: PVC\n")
    end

    it "asks the description prompt what the import asks: the description as code cuts it, in the plan and in the run (#100)" do
      stub_openai_pipeline
      described = product_with_images(1, original_title: "Messmer", description: "FNC Select – Artistry in every detail.\nEX: extra ship parts #{'and a cliff ' * 40}\nDeposit:79USD(paid now)")
      requests = []
      allow(Ai::Prompts::ProductCopy).to receive(:request).and_wrap_original { |original, *args, **options| original.call(*args, **options).tap { |request| requests << request } }

      benchmark([ described ]).plan
      benchmark([ described ]).run

      expect(requests.size).to eq(3)
      expect(requests.map { |request| request.texts.sole.text }).to all(end_with("Supplier's description, line 1: EX: extra ship parts #{'and a cliff ' * 40}".strip + "\n</product>"))
      expect(requests.map { |request| request.texts.sole.text }).not_to include(a_string_matching(/79USD|Deposit|FNC Select/))
    end

    # Owner, 2026-12-11 (#44).
    it "asks the analysis what the import asks: the description as code cuts it, in the plan and in the run" do
      stub_openai_pipeline
      described = product_with_images(1, original_title: "Messmer", description: "FNC Select – Artistry in every detail.\nEX: extra ship parts\nDeposit:79USD(paid now)")
      requests = []
      allow(Ai::Prompts::ProductAnalysis).to receive(:request).and_wrap_original { |original, *args, **options| original.call(*args, **options).tap { |request| requests << request } }

      benchmark([ described ]).plan
      benchmark([ described ]).run

      expect(requests.map { |request| request.texts.sole.text }).to all(include("Line 1: EX: extra ship parts\n</supplier_description>"))
      expect(requests.map { |request| request.texts.sole.text }).not_to include(a_string_matching(/79USD|Deposit|FNC Select/))
      expect(requests.size).to eq(3)
    end

    it "shows the description the approved photos where the text in use says so: the analysis' photos, fetched once" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ], 3 => "approved"))
      DescriptionInstruction.create!(Ai::Prompts::ProductCopy::BUILT_IN.to_h.merge(photos_in_data: true, action: "saved", saved_by: "owner@example.com"))

      result = benchmark([ products.first ]).run

      copy, analysis = %w[product_copy product_analysis].map { |schema| openai_requests.select { |body| openai_schema(body) == schema }.sole }
      expect(openai_images(copy).size).to eq(2)
      expect(openai_images(copy)).to eq(openai_images(analysis))
      expect(copy["instructions"]).to include(Ai::Prompts::ProductCopy::PHOTOS)
      expect(result["first_pass"]["products"].sole).to include("downloads" => 3)
      expect(result["summary"]["second_pass"]).to include("paid_calls" => 0, "downloads" => 0)
    end

    it "books every call under the run's key" do
      stub_openai_pipeline

      benchmark(products).run

      expect(AiRequest.where.not(run_key: "benchmark-1")).to be_empty
      expect(AiRequest.paid.pluck(:product_id).uniq).to match_array(products.map(&:id))
    end

    it "writes nothing into the supplier's data" do
      stub_openai_pipeline
      snapshot = -> { products.map { |product| product.reload.attributes.merge("variants" => product.variants.count, "changes" => product.changes_log.count) } }
      before = snapshot.call

      benchmark(products).run

      expect(snapshot.call).to eq(before)
      expect(ProductChange.count).to eq(0)
    end

    it "stops at the cost cap and says so" do
      stub_openai_pipeline
      capped = Ai::Client.new(provider: Ai::Providers::OpenAi.new(api_key: AiHelpers::TEST_API_KEY), run_key: "benchmark-1", run_limit: BigDecimal("0.003"))

      result = benchmark(products, client: capped).run

      expect(result["summary"]["stopped"]).to include("cost cap of this run is used up")
      expect(result["first_pass"]["products"].size).to eq(1)
      expect(result["first_pass"]["products"].sole["error"]).to start_with("Ai::BudgetExceededError")
      expect(result["second_pass"]).to be_nil
      expect(AiRequest.paid.sum(:estimated_cost)).to be <= BigDecimal("0.003")
    end

    it "stops at once when the key is rejected" do
      stub_openai(openai_http(openai_error(code: "invalid_api_key"), status: 401))

      result = benchmark(products).run

      expect(openai_requests.size).to eq(1)
      expect(result["summary"]).to include("products_finished" => 0, "stopped" => "OpenAI rejected the API key or its permissions (HTTP 401).")
    end

    it "stops at once when the supplier's image host refuses access" do
      stub_openai_pipeline
      refusing = Object.new
      refusing.define_singleton_method(:open) do |_supplier, &block|
        block.call(FakeWorkspace.new(failures: ProductImage.pluck(:id).index_with { Http::BlockedError.new("cdn answered HTTP 403", status: 403) }))
      end

      result = benchmark(products, workspaces: refusing).run

      expect(result["summary"]).to include("products_finished" => 0, "stopped" => "cdn answered HTTP 403")
      expect(result["first_pass"]["products"].size).to eq(1)
      expect(result["second_pass"]).to be_nil
      expect(openai_requests).to be_empty
    end

    it "carries on after a product that fails, and reports the failure" do
      analyses = [ openai_http(openai_error(message: "Bad request", code: "invalid_value"), status: 400) ]
      stub_openai_pipeline("product_analysis" => -> { analyses.shift || openai_http(openai_answer(AiHelpers::SAMPLE_ANALYSIS)) })

      result = benchmark(products).run

      rows = result["first_pass"]["products"]
      expect(rows.first["error"]).to eq("Ai::ProviderError: OpenAI answered HTTP 400: Bad request")
      expect(rows.first).not_to include("fatal")
      expect(rows.last).to include("copy")
      expect(result["summary"]).to include("products_finished" => 1, "products_failed" => 1, "stopped" => nil)
      expect(Ai::BenchmarkReport.result_text(result)).to include("Failures:", "#{products.first.id}: Ai::ProviderError")
    end

    it "gives up after three failures in a row" do
      stub_openai(openai_http(openai_error(message: "Bad request"), status: 400))
      many = Array.new(5) { product_with_images(2) }

      result = benchmark(many).run

      expect(result["first_pass"]["products"].size).to eq(3)
      expect(result["summary"]["stopped"]).to eq("3 products in a row failed")
    end

    it "notes a product none of whose images may be shown" do
      stub_openai_pipeline("content_review" => openai_review(1 => [ "excluded", "exposed_genitals" ], 2 => [ "excluded", "explicit_sexual_act" ]))

      result = benchmark([ product_with_images(2) ]).run

      row = result["first_pass"]["products"].sole
      expect(row).to include("review" => { "approved" => 0, "manual_review" => 0, "excluded" => 2 }, "note" => "No image passed the content review; nothing was analysed.")
      expect(row).not_to include("analysis", "copy")
      expect(openai_requests.size).to eq(1)
    end
  end

  describe Ai::BenchmarkReport do
    before { seed_ai_prices }

    it "writes the result as JSON and as text" do
      stub_openai_pipeline
      result = benchmark([ product_with_images(2, original_title: "Messmer") ]).run

      Dir.mktmpdir do |directory|
        json, text = described_class.write(result, directory: directory)

        expect(json).to eq(File.join(directory, "benchmark-1.json"))
        expect(JSON.parse(File.read(json))).to eq(JSON.parse(JSON.generate(result)))
        expect(File.read(text)).to include(
          "AI benchmark benchmark-1", "Messmer", "Cost per product: average 0.001350 USD", "content_review",
          "Second pass over the same products: 0 paid calls, 4 answers from the cache, 0 image downloads",
          "Costs are estimates"
        )
      end
    end
  end
end
