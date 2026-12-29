require "rails_helper"

# One product, a run and the model (#165; OlderProducts::AskModel,
# Ai::Tasks::CompareStatue): the pictures go through the content review, only
# approved ones are shown on, and each answer is kept with what was asked.
# The pictures are drawn in Ruby, the model is a stand-in.
RSpec.describe OlderProducts::AskModel do
  let!(:supplier) { create(:fnc_supplier) }
  let(:run) { ModelComparisonRun.create!(requested_by: "anna@example.com", questions_count: 2) }
  let(:shop_title) { "Made-up Saga - Mira | 1:6 Resin Statue | by Nimbus Studio" }
  let(:own) { [ 1, 2, 3 ].map { |place| shop_picture_url("1-#{place}") } }
  let(:titles) { { 100 => "【PRE-ORDER】Nimbus Studio 1:6 Harbour Mira", 101 => "【PRE-ORDER】Nimbus Studio 1:6 Winter Mira" } }
  let(:product) do
    questions = titles.map { |id, title| OlderProducts::ModelQuestions::Question.new(shopify_product_id: "gid://shopify/Product/1", external_id: id.to_s, product_title: shop_title, card_title: title, product_pictures: own, card_picture: card_picture_url(id)) }
    OlderProducts::ModelQuestions::Product.new(id: "gid://shopify/Product/1", on_offer: true, questions: questions)
  end
  # What the review says of the pictures, by their number on the sheet: 1 to 3 the shop's, 4 and 5 the listings'.
  let(:review) { Hash.new("approved") }
  let(:comparison) { ->(_body) { openai_http(openai_answer(AiHelpers::SAMPLE_COMPARISON)) } }

  around { |example| with_env("OPENAI_API_KEY" => AiHelpers::TEST_API_KEY, "IMPORT_AI_ENABLED" => "true", **PictureHelpers::SHOP_ENV) { example.run } }

  before do
    seed_ai_prices
    own.each_with_index { |url, index| stub_picture(url, seed: index + 1) }
    titles.each_key { |id| stub_picture(card_picture_url(id), seed: id) }
    stub_openai_with { |body| openai_schema(body) == "content_review" ? openai_review(review_numbers(body).index_with { |number| review[number] }) : comparison.call(body) }
  end

  def ask = described_class.new(run, supplier).about(product)
  def compared = openai_requests.select { |body| openai_schema(body) == "listing_comparison" }
  def rows = ModelComparison.order(:id).map { |row| [ row.external_id.to_i, row.result, row.same_statue, row.likelihood ].compact }

  it "shows the two titles and the pictures of both sides, and keeps the answer with what it was asked about" do
    ask

    expect(rows).to eq([ [ 100, "answered", "yes", 95 ], [ 101, "answered", "yes", 95 ] ])
    expect(ModelComparison.first).to have_attributes(
      product_title: shop_title, card_title: titles[100], product_pictures: own, card_picture: card_picture_url(100), model_comparison_run_id: run.id, shown_pictures: own,
      model: "gpt-6.1-terra", prompt_version: "1", rules_version: Ai::ContentRules::VERSION, asked_digest: product.questions.first.digest
    )
    expect(compared.map { |body| [ body["model"], openai_images(body).size ] }).to eq([ [ "gpt-6.1-terra", 4 ] ] * 2)
    text = openai_text(compared.first)
    expect(text).to include("Title: #{shop_title}", "Title: #{titles[100]}", "The 3 photos that follow are", "The photo that follows is")
    # No address, no ID, and not what the code thinks of the pair.
    expect(text).not_to match(/http|Product\/1|\b100\b|near|clarif/)
    expect(compared.first["instructions"]).to eq(Ai::Prompts::StatueComparison::INSTRUCTIONS)
  end

  it "fetches each picture once, from its stored address" do
    ask
    expect(a_request(:get, /cdn/)).to have_been_made.times(5)
    [ *own, card_picture_url(100), card_picture_url(101) ].each { |url| expect(a_request(:get, url)).to have_been_made.once }
  end

  it "records what each call costs under the run, the content review's too" do
    ask
    expect(AiRequest.pluck(:run_key).uniq).to eq([ ModelComparisonRun::KEY ])
    expect(AiRequest.group(:purpose).count).to eq("content_review" => 1, "statue_comparison" => 2)
    expect(ModelComparisonRun.spent).to eq(AiRequest.sum(:estimated_cost)).and be_positive
  end

  describe "approved pictures only" do
    it "leaves out a picture the review did not approve" do
      review[2] = [ "excluded", "exposed_genitals" ]
      ask
      expect(compared.map { |body| openai_images(body).size }).to eq([ 3, 3 ])
      expect(openai_text(compared.first)).to include("The 2 photos that follow are")
      expect(ModelComparison.pluck(:shown_pictures).uniq).to eq([ [ own[0], own[2] ] ])
    end

    it "notes what was not approved, also where no answer follows, and lets go of what is approved later" do
      HeldBackPicture.create!(url: own[0], status: "excluded")
      HeldBackPicture.create!(url: "https://another.example/1.jpg", status: "excluded")
      review[2] = [ "excluded", "exposed_genitals" ]
      review[5] = [ "uncertain", "possible_minor" ]
      allow(self).to receive(:comparison).and_return(->(_body) { openai_http(openai_error, status: 400) })
      expect { ask }.to raise_error(Ai::ProviderError)
      expect(rows).to be_empty
      expect(HeldBackPicture.statuses).to eq("https://another.example/1.jpg" => "excluded", own[1] => "excluded", card_picture_url(101) => "manual_review")
    end

    # Sheet: 1 is left out, 2 needs a closer look, which does not come to an end.
    { "an error" => -> { openai_http(openai_error, status: 400) }, "a person's stop" => -> { run.stop!(by: "anna@example.com") && openai_http(openai_error, status: 503) },
      "the ceiling" => -> { raise Ai::BudgetExceededError.new(limit: :run) } }.each do |what, ends|
      it "notes what the review recorded before #{what} ended it" do
        stub_openai_with { |body| review_numbers(body).one? ? instance_exec(&ends) : openai_review({ 1 => [ "excluded", "exposed_genitals" ], 2 => [ "uncertain", "possible_minor" ], 3 => "approved", 4 => "approved", 5 => "approved" }) }
        expect { ask }.to raise_error(StandardError)
        expect(HeldBackPicture.statuses).to eq(own[0] => "excluded")
      end
    end

    it "notes what was reviewed before, also where a later picture does not come" do
      ImageReview.create!(sha256: Digest::SHA256.hexdigest(picture_file(1)), provider: Ai::PROVIDER, model: FeedSettings.ai_vision_model, prompt_version: Ai::Prompts::ContentReview::VERSION, rules_version: Ai::ContentRules::VERSION, status: "excluded", basis: "single_image", reasons: [ "exposed_genitals" ])
      stub_request(:get, own[1]).to_timeout
      expect { ask }.to raise_error(described_class::Unanswered)
      expect(HeldBackPicture.statuses).to eq(own[0] => "excluded")
    end

    it "asks nothing about a listing whose picture was not approved, and about none where the shop has no approved one" do
      review[4] = [ "excluded", "exposed_genitals" ]
      ask
      expect(rows).to eq([ [ 100, "held_back" ], [ 101, "answered", "yes", 95 ] ])

      ModelComparison.delete_all
      ImageReview.delete_all
      AiResult.delete_all
      [ 1, 2, 3 ].each { |number| review[number] = [ "excluded", "exposed_genitals" ] }
      review.delete(4)
      openai_requests.clear
      ask
      expect(rows).to eq([ [ 100, "held_back" ], [ 101, "held_back" ] ])
      expect(compared).to be_empty
    end

    it "shows nothing of a side with a picture that excludes a product as a whole" do
      review[3] = [ "excluded", "sexualised_minor" ]
      ask
      expect(rows.map(&:second)).to eq(%w[held_back held_back])
      expect(compared).to be_empty
    end

    it "shows a picture nobody could decide about to nobody" do
      review[4] = [ "uncertain", "possible_minor" ]
      ask
      expect(rows.first).to eq([ 100, "held_back" ])
    end
  end

  describe "a picture that is not to be had" do
    it "goes without one that is gone, and asks nothing where none is left" do
      stub_request(:get, own.first).to_return(status: 404)
      stub_request(:get, card_picture_url(100)).to_return(status: 404)
      ask
      expect(rows).to eq([ [ 100, "unavailable" ], [ 101, "answered", "yes", 95 ] ])
      expect(openai_images(compared.first).size).to eq(3)
    end

    it "is another time's where the server did not answer: nothing is asked or written" do
      stub_request(:get, own.last).to_timeout
      expect { ask }.to raise_error(described_class::Unanswered)
      expect(openai_requests).to be_empty
      expect(rows).to be_empty
      stub_request(:get, own.last).to_return(status: 503)
      expect { ask }.to raise_error(described_class::Unanswered)
    end

    it "leaves out a web page, and gives up the one question whose picture it stands for" do
      stub_page(own.last)
      stub_page(card_picture_url(100))
      expect(ask).to be(true)
      expect(rows).to eq([ [ 100, "unavailable" ], [ 101, "answered", "yes", 95 ] ])
      expect(ModelComparison.last.shown_pictures).to eq(own.first(2))
      expect(run.reload.in_a_row).to eq({})
    end

    it "does not know what a page means while its server sent no picture: the question waits, and the others are none the worse" do
      titles.each_key { |id| stub_page(card_picture_url(id)) }
      expect(ask).to be(false)
      expect(rows).to be_empty
      expect(run.reload.in_a_row).to eq("listing_pages" => 1)
      own.each { |url| stub_request(:get, url).to_return(status: 418) }
      expect(ask).to be(false)
      expect(run.reload.in_a_row).to eq("listing_pages" => 2, "shop_pages" => 1)
      expect(rows).to be_empty
    end

    it "goes without one whose data breaks off after a good header" do
      file = picture_file(2)
      stub_picture(own[1], body: file.byteslice(0, file.bytesize / 2))
      ask
      expect(rows.map(&:second)).to eq(%w[answered answered])
      expect(ModelComparison.first.shown_pictures).to eq([ own[0], own[2] ])
    end

    it "passes a refusal on, before a model is asked" do
      stub_request(:get, card_picture_url(101)).to_return(status: 429)
      expect { ask }.to raise_error(Http::RateLimitedError)
      expect(openai_requests).to be_empty
    end
  end

  describe "an answer that is none" do
    it "is kept as what it is: a refusal, one cut off, one out of its bounds" do
      answers = [ openai_http(openai_refusal), openai_http(openai_answer({ "same_statue" => "yes", "likelihood" => 140, "differences" => [] })) ]
      comparison_answers = answers.each
      allow(self).to receive(:comparison).and_return(->(_body) { comparison_answers.next })
      ask
      expect(rows.map(&:second)).to eq(%w[refused unusable])

      ModelComparison.delete_all
      AiResult.delete_all
      cut = openai_http(openai_answer({}).merge("status" => "incomplete", "incomplete_details" => { "reason" => "max_output_tokens" }))
      allow(self).to receive(:comparison).and_return(->(_body) { cut })
      ask
      expect(rows.map(&:second)).to eq(%w[unusable unusable])
    end

    it "keeps the differences it names, in short sentences of one line" do
      named = [ { "aspect" => "pose", "detail" => "The left\narm is raised.#{' x' * 400}" } ]
      allow(self).to receive(:comparison).and_return(->(_body) { openai_http(openai_answer({ "same_statue" => "no", "likelihood" => 4, "differences" => named })) })
      ask
      expect(ModelComparison.first.differences).to match([ { "aspect" => "pose", "detail" => a_string_starting_with("The left arm is raised.").and(satisfy { |text| text.size <= 300 }) } ])
    end
  end

  describe "before each call" do
    it "asks no more once the run was stopped, and writes nothing more" do
      allow(self).to receive(:comparison).and_return(->(_body) { run.stop!(by: "anna@example.com") && openai_http(openai_answer(AiHelpers::SAMPLE_COMPARISON)) })
      expect { ask }.to raise_error(described_class::Closed)
      expect(compared.size).to eq(1)
      expect(rows).to be_empty
    end

    it "asks no more once model work was switched off" do
      allow(self).to receive(:comparison).and_return(->(_body) { ENV.delete("IMPORT_AI_ENABLED") && openai_http(openai_answer(AiHelpers::SAMPLE_COMPARISON)) })
      expect { ask }.to raise_error(described_class::SwitchedOff)
      expect(compared.size).to eq(1)
      expect(rows.size).to eq(1)
    end

    it "asks no more than the ceiling allows, a call that failed without a word of its cost counted in full" do
      other = AiRequest.create!(provider: "openai", model: "gpt-6.1-terra", purpose: "statue_comparison", prompt_version: "1", fingerprint: "a" * 64, run_key: ModelComparisonRun::KEY, started_at: Time.current,
                                status: "failed", cost_basis: "none", reserved_cost: "2.9999", estimated_cost: 0)
      expect(ModelComparisonRun.spent).to eq(BigDecimal("2.9999"))
      expect { ask }.to raise_error(Ai::BudgetExceededError) { |error| expect(error.limit).to eq(:run) }
      expect(openai_requests).to be_empty
      other.update!(run_key: "statue-comparison-0")
      ask
      expect(rows.size).to eq(2)
    end

    it "keeps within the budgets that exist" do
      with_env("AI_DAILY_BUDGET_USD" => "0.0001") { expect { ask }.to raise_error(Ai::BudgetExceededError) { |error| expect(error.limit).to eq(:daily) } }
      expect(openai_requests).to be_empty
    end

    it "sends each call once: one that failed may have been paid for" do
      allow(self).to receive(:comparison).and_return(->(_body) { openai_http(openai_error, status: 503) })
      expect { ask }.to raise_error(Ai::ProviderError)
      expect(compared.size).to eq(1)
    end
  end

  it "does not pay for the same question or the same picture twice" do
    ask
    ModelComparison.delete_all
    expect { ask }.not_to change(openai_requests, :size)
    expect(rows.size).to eq(2)
  end
end
