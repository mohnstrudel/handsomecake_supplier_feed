require "rails_helper"

# The words of a product's page (#77, PR 4): the three cards above the title,
# the origin of a prepared value, the main action beside the title and the
# open points.
RSpec.describe Admin::ProductHelper, type: :helper do
  let(:supplier) { create(:fnc_supplier) }
  let(:product) { create(:product, :published, supplier: supplier) }
  let(:tab) { helper.admin_product_preparation_path(product) }

  def entry(code, detail = nil, **extra) = { "code" => code, "detail" => detail, **extra.transform_keys(&:to_s) }.compact
  def step(name, status = "succeeded", **attributes) = ImportStep.new(name: name, status: status, **attributes)
  def model_steps(status = "succeeded") = described_class::MODEL_STEPS.map { |name| step(name, status) }

  def prepared(state: "ready", reviews: [], exclusions: [], **attributes)
    build(:prepared_product, state: state, review_reasons: reviews, exclusion_reasons: exclusions, **attributes)
  end

  def head(prepared = nil, steps: [], images: nil) = Admin::ProductHead.new(product, prepared: prepared, steps: steps, images: images)
  def image(status) = build(:prepared_image, status: status, reviewed_status: status)
  def html(fragment) = Nokogiri::HTML5.fragment(fragment.to_s)

  describe "#ai_review_card" do
    def card(*args, **options) = helper.ai_review_card(head(*args, **options))

    it "says Not run for a listing nobody prepared, and leads to the tab" do
      expect(helper.ai_review_card(head)).to have_attributes(label: "AI review", line: "Not run.", tone: :neutral, path: tab)
    end

    it "names an excluded product's first exclusion, as an error, at the open points" do
      excluded = prepared(state: "excluded", exclusions: [ entry("not_a_statue", "An action figure."), entry("explicit_content") ], reviews: [ entry("studio_missing") ])

      expect(card(excluded, steps: model_steps)).to have_attributes(line: "Excluded: Not a statue.", tone: :error, path: "#open-points")
    end

    it "names a step that failed, as an error, at the steps" do
      steps = model_steps.map { |candidate| candidate.name == "analysis" ? step("analysis", "failed") : candidate }

      expect(card(prepared(state: "failed", reviews: [ entry("studio_missing") ]), steps: steps)).to have_attributes(line: "Failed at the AI's look at the product.", tone: :error, path: "#steps")
    end

    it "names the main open reason with the number of the others, at the reason's section" do
      reviews = [ entry("model_concerns", "Base looks cropped | Two figures"), entry("character_missing"), entry("copy_length") ]
      found = card(prepared(state: "review", reviews: reviews), steps: model_steps)

      expect(found).to have_attributes(line: "Character missing +2 more", tone: :review)
      expect(found.path).to eq("##{Admin::ImportsHelper::REASON_SECTIONS.fetch('character_missing', 'open-points')}")
      doubts = [ entry("model_concerns", "Base looks cropped | Two figures"), entry("copy_length") ]
      expect(card(prepared(state: "review", reviews: doubts), steps: model_steps)).to have_attributes(line: "Base looks cropped +1 more", path: "#open-points")
      expect(card(prepared(state: "review", reviews: [ entry("full_price_unknown") ]), steps: model_steps).path).to eq("#shop-entries")
    end

    it "says what a blocked step waits for, or that a run is pending" do
      steps = model_steps.map { |candidate| candidate.name == "copy" ? step("copy", "blocked", blocked_reason: "ai_disabled") : candidate }

      expect(card(prepared(state: "waiting"), steps: steps)).to have_attributes(line: "Pending: the AI is switched off in the settings (IMPORT_AI_ENABLED).", tone: :info, path: tab)
      expect(card(prepared(state: "waiting", run_requested_at: 1.minute.ago), steps: model_steps)).to have_attributes(line: "Pending: being prepared\u2026", tone: :info)
      expect(card(prepared(state: "waiting", notes: [ entry("image_order_kept") ]), steps: steps).path).to eq("#open-points")
    end

    it "says Not run while a step that asks a model has not run" do
      steps = model_steps.reject { |candidate| candidate.name == "translation" } + [ step("translation", "pending") ]

      expect(card(prepared, steps: steps)).to have_attributes(line: "Not run.", tone: :neutral)
      expect(card(prepared, steps: model_steps.first(3))).to have_attributes(line: "Not run.")
    end

    it "says Analysis complete in its own colour only where nothing is excluded, failed, open, waiting or not run" do
      expect(card(prepared, steps: model_steps)).to have_attributes(line: "Analysis complete.", tone: :ai, path: tab)

      [
        card(prepared(state: "review", reviews: [ entry("character_unconfirmed") ]), steps: model_steps),
        card(prepared(state: "review", reviews: [ entry("few_images_left") ]), steps: model_steps),
        card(prepared(state: "failed"), steps: model_steps + [ step("pricing", "failed") ]),
        card(prepared, steps: model_steps.drop(1)),
        card(prepared(state: "excluded", exclusions: [ entry("not_a_statue") ]), steps: model_steps)
      ].each { |found| expect(found.line).not_to eq("Analysis complete.") }
      # A reason a person accepted is no longer open.
      accepted = entry("character_unconfirmed", "Messmer?", acknowledged: true, acknowledged_by: "anna@example.com")
      expect(card(prepared(reviews: [ accepted ]), steps: model_steps).line).to eq("Analysis complete.")
    end

    it "leads to the tab Prepared data with the same anchor from the other two tabs" do
      excluded = prepared(state: "excluded", exclusions: [ entry("not_a_statue") ])

      expect(helper.ai_review_card(head(excluded, steps: model_steps), tab: :history).path).to eq("#{tab}#open-points")
      expect(helper.ai_review_card(head(prepared, steps: model_steps), tab: :supplier).path).to eq(tab)
    end
  end

  describe "#image_review_card" do
    it "says Not run before an image was reviewed, and Pending while the review waits" do
      expect(helper.image_review_card(head(prepared, images: []))).to have_attributes(label: "Image review", line: "Not run.", tone: :neutral, path: "#images")
      waiting = helper.image_review_card(head(prepared, images: [], steps: [ step("image_review", "blocked", blocked_reason: "ai_budget") ]))
      expect(waiting).to have_attributes(line: "Pending: the AI budget is used up.", tone: :info)
      expect(helper.image_review_card(head)).to have_attributes(line: "Not run.")
    end

    it "counts the approved images of all, and says what is to decide and what is excluded" do
      expect(helper.image_review_card(head(prepared, images: [ image("approved") ]))).to have_attributes(line: "1 / 1 approved.", tone: :success)
      mixed = [ image("approved"), image("approved"), image("manual_review"), image("excluded") ]
      expect(helper.image_review_card(head(prepared, images: mixed))).to have_attributes(line: "2 / 4 approved. 1 to decide. 1 excluded.", tone: :review)
      expect(helper.image_review_card(head(prepared, images: [ image("excluded"), image("approved") ]))).to have_attributes(line: "1 / 2 approved. 1 excluded.", tone: :success)
      expect(helper.image_review_card(head(prepared, images: [ image("excluded"), image("manual_review") ]))).to have_attributes(line: "0 / 2 approved. 1 to decide. 1 excluded.", tone: :error)
      expect(helper.image_review_card(head(prepared, images: [ image("approved") ]), tab: :supplier).path).to eq("#{tab}#images")
    end
  end

  describe "#ai_usage_card" do
    it "counts the calls, those from the cache and their cost, and leads to the calls on the tab History" do
      create_list(:ai_request, 3, product: product, estimated_cost: BigDecimal("0.0034"))
      create(:ai_request, product: product, status: "cached")

      expect(helper.ai_usage_card(head)).to have_attributes(label: "AI usage", line: "3 calls \u00b7 1 cached \u00b7 0.0102 USD", tone: :info,
                                                           path: "#{helper.history_admin_product_path(product)}#ai-calls")
    end

    it "says No calls where no model was asked" do
      expect(helper.ai_usage_card(head).line).to eq("No calls.")
      create(:ai_request, product: product, estimated_cost: BigDecimal("0.01"))
      expect(helper.ai_usage_card(head).line).to eq("1 call \u00b7 0 cached \u00b7 0.0100 USD")
    end
  end

  # The brief's third check: a star only where the stored origin is the model's.
  describe "#version_line_source" do
    def line(**attributes) = PreparedVersionLine.new(label: "A", **attributes)

    it "says which words of the supplier a line is from" do
      expect(helper.version_line_source(line(text: "Tokomaki", source: "option", details: { "option" => "Version", "value" => "A: Tokomaki" }))).to eq(
        "From the supplier's option “Version”: “A: Tokomaki”."
      )
      expect(helper.version_line_source(line(text: "Girl", source: "description", details: { "option" => "Version", "value" => "A", "lines" => [ 3 ] }))).to eq(
        "From line 3 of the supplier's description, for “A” of the option “Version”."
      )
      expect(helper.version_line_source(line(text: "A and B", source: "letters", details: { "option" => "Version", "value" => "Both", "members" => %w[A B] }))).to eq(
        "From “Both” of the supplier's option “Version”: the letters of the set, joined by each language's own word."
      )
    end

    it "says that a person wrote a line, or emptied it, whatever its source was" do
      expect(helper.version_line_source(line(text: "Mine", source: "option", locked_fields: %w[text]))).to eq("Written by a person.")
      expect(helper.version_line_source(line(text: nil, source: "option", locked_fields: %w[text]))).to eq("Left empty by a person: the description gets no line for it.")
    end

    it "says that a person's line is kept and not sent where its letter moved to other variants" do
      mine = line(text: "Mine", source: "option", locked_fields: %w[text])

      expect(helper.version_line_source(mine, outdated: true)).to eq(
        "Written by a person when A was on other variants than now: it is kept and not sent. Tick “Still right”, change the line, or unlock it."
      )
      expect(helper.version_line_source(mine, outdated: false)).to eq("Written by a person.")
    end

    it "says that the lines are not written yet where the step never ran, and keeps what it knows of a line that is there" do
      waiting = "Not written yet: the preparation writes the lines on its next run (“Prepare again”)."

      expect(helper.version_line_source(nil, written: false)).to eq(waiting)
      expect(helper.version_line_source(line(text: nil), written: false)).to eq(waiting)
      expect(helper.version_line_source(line(text: "Mine", locked_fields: %w[text]), written: false)).to eq("Written by a person.")
      expect(helper.version_line_source(nil, written: true)).to start_with("Nothing says it")
    end

    it "says that nothing names the letter where there is no line" do
      nothing = "Nothing says it: neither the supplier's option values nor a labelled line of its description. Write the line."

      expect(helper.version_line_source(nil)).to eq(nothing)
      expect(helper.version_line_source(line(text: nil))).to eq(nothing)
    end

    it "says where a line in another language is from" do
      own = ->(fields = [], of: "with LED") { line(text: "with LED", translations: { "de" => { "text" => "mit LED", "of" => of } }, locked_fields: fields) }

      expect(helper.line_translation_source(own.call, "de")).to eq("Translated with the description.")
      expect(helper.line_translation_source(own.call, "fr")).to eq("Empty: as shown in grey.")
      expect(helper.line_translation_source(own.call(of: "with a base"), "de")).to eq("Empty: as shown in grey.")
      expect(helper.line_translation_source(own.call(%w[translation_de]), "de")).to eq("Written by a person.")
      expect(helper.line_translation_source(own.call(%w[translation_fr]), "fr")).to eq("Left empty by a person: as in English.")
      expect(helper.line_translation_source(own.call(%w[translation_de], of: "with a base"), "de")).to eq("Written by a person for another English line than there is now: it is kept and not sent.")
      expect(helper.line_translation_source(nil, "de")).to eq("Empty: as shown in grey.")
    end

    it "says of an Exclusive without a line that code is not sure what the extra is" do
      nothing = "The supplier's words name no thing code is sure of for the extra “Exclusive” stands for: the description gets no line for it. Write the line."

      expect(helper.version_line_source(nil, label: "Exclusive")).to eq(nothing)
      expect(helper.version_line_source(PreparedVersionLine.new(label: "Exclusive"))).to eq(nothing)
      expect(helper.version_line_source(nil, label: "A")).to start_with("Nothing says it")
    end

    it "escapes the supplier's words like every text of a view" do
      words = helper.version_line_source(line(text: "x", source: "option", details: { "option" => "<b>", "value" => "<script>" }))

      expect(html(helper.content_tag(:p, words)).css("b, script")).to be_empty
    end
  end

  describe "OpenPoints" do
    def points(**own) = described_class::OpenPoints.new(**{ excluded: [], to_settle: [], findings: [], errors: [], accepted: [], notes: [] }.merge(own))

    it "waits for a person where something is to settle, found or failed, and not for a note, an accepted point or an excluded product" do
      %i[to_settle findings errors].each { |group| expect(points(group => [ "x" ])).to be_waiting }
      expect(points).not_to be_waiting
      expect(points(accepted: [ "x" ], notes: [ "x" ])).not_to be_waiting
      expect(points(excluded: [ "x" ], to_settle: [ "x" ])).not_to be_waiting
    end
  end

  describe "#origin_mark" do
    it "has a word and an icon for every origin a prepared field can have" do
      expect(described_class::ORIGIN_MARKS.keys).to match_array(PreparedFields::ORIGINS)
      expect(described_class::ORIGIN_MARKS.values.map(&:first) - Admin::IconHelper::ICONS.keys).to be_empty
    end

    let(:record) { prepared }

    def mark(field, **options) = html(helper.origin_mark(record, field, **options))

    it "marks a value the model set with the star and the word" do
      record.prepare("model", character: "Messmer")

      expect(mark("character").at_css(".origin-ai svg")).to be_present
      expect(mark("character").text.squish).to eq("Model")
      expect(mark("character").at_css(".origin")["title"]).to eq("Written or recognised by a model")
    end

    it "gives a title built by rule no star, also where the model named the character it is built from" do
      record.prepare("model", character: "Messmer")
      record.prepare("derived", title: "Elden Ring - Messmer | 1:6 Resin Statue | by Dragon Studio")
      record.prepare("supplier", studio: "Dragon Studio")

      expect(mark("title").css(".origin-ai")).to be_empty
      expect(mark("title").text.squish).to eq("Rule")
      expect(mark("studio").css(".origin-ai")).to be_empty
      expect(mark("studio").text.squish).to eq("Supplier")
      star = html(helper.icon("sparkles")).at_css("svg").inner_html
      expect([ mark("title"), mark("studio") ].map { |own| own.at_css("svg").inner_html }).not_to include(star)
      expect(helper.origin_mark(record, "theme")).to be_nil
    end

    it "locks a value a person set, offers to unlock it, and stars it again after the unlock only where the model set it" do
      record.prepare("model", character: "Messmer")
      record.correct(character: "Messmer the Impaler")
      unlock = helper.unlock_admin_product_preparation_path(product, field: "character")
      locked = mark("character", unlock: unlock)

      expect(locked.at_css(".origin-locked svg")).to be_present
      expect(locked.at_css(".origin-locked").text.squish).to eq("Person")
      expect(locked.at_css(".origin-locked")["title"]).to eq("You changed this value. No later run and no model overwrites it.")
      expect(locked.css(".origin-ai")).to be_empty
      form = locked.at_css("form")
      expect([ form["action"], form.at_css("input[name='_method']")["value"], form.at_css("button").text.squish ]).to eq([ unlock, "patch", "Unlock" ])
      expect(mark("character", unlock: unlock, busy: true).at_css("button")["disabled"]).to be_present
      expect(mark("character").css("form")).to be_empty

      record.unlock("character")
      expect(mark("character").css("form, .origin-locked, .origin-ai")).to be_empty
      expect(mark("character").at_css(".origin")["title"]).to eq("Set by a person")
      expect(mark("character").text.squish).to eq("Person")
      record.prepare("model", character: "Messmer")
      expect(mark("character").at_css(".origin-ai")).to be_present
    end
  end

  describe "#main_action" do
    let(:shop) do
      instance_double(Shopify::Overview, configured?: true, busy?: false, pushable?: false, preview: nil, link: nil, activation_offered?: false, in_the_way: [],
                                         chain_step: nil, chain_offered?: false, chain_next: nil, domain: "example.myshopify.com")
    end

    def action(prepared, steps: [], shop: self.shop) = helper.main_action(product, prepared, steps, shop)
    def form_of(found) = [ found.label, found.method, found.path, found.kind ]

    it "prepares a listing nobody prepared, and offers nothing for one whose details were never read" do
      expect(form_of(action(nil))).to eq([ "Prepare product", :post, "/admin/products/#{product.id}/preparation", :button ])
      product.update!(published_at: nil, extraction_status: "pending")
      expect(action(nil)).to be_nil
    end

    it "says that a run is pending, and offers nothing for a joined product or one the content review excluded" do
      expect(action(prepared(run_requested_at: 1.minute.ago))).to have_attributes(label: "being prepared\u2026", kind: :badge)
      expect(action(prepared(hold: "joined"))).to be_nil
      expect(action(prepared(state: "excluded", exclusions: [ entry("explicit_content") ]))).to be_nil
    end

    it "releases a held product" do
      %w[paused excluded].each do |hold|
        expect(form_of(action(prepared(hold: hold)))).to eq([ "Release", :patch, "/admin/products/#{product.id}/preparation/hold?state=release", :button ])
      end
    end

    it "retries the steps that failed" do
      expect(form_of(action(prepared(state: "review", reviews: [ entry("studio_missing") ]), steps: [ step("copy", "failed") ])))
        .to eq([ "Retry failed steps", :post, "/admin/products/#{product.id}/preparation/run?retry=failed", :button ])
    end

    it "leads to what is missing or undecided, and finishes the review only where nothing else is open" do
      missing = prepared(state: "review", reviews: [ entry("model_concerns", "x"), entry("character_missing") ])
      found = action(missing)
      expect(found).to have_attributes(label: "Enter character", method: :get, kind: :link)
      expect(found.path).to eq("##{Admin::ImportsHelper::REASON_SECTIONS.fetch('character_missing', 'open-points')}")
      expect(action(prepared(state: "review", reviews: [ entry("full_price_unknown") ]))).to have_attributes(label: "See what is open", path: "#shop-entries", kind: :link)

      doubts = prepared(state: "review", reviews: [ entry("model_concerns", "x"), entry("few_images_left") ])
      expect(form_of(action(doubts))).to eq([ "Finish review", :patch, "/admin/products/#{product.id}/preparation/review", :button ])
      expect(action(prepared(state: "review", reviews: [ entry("manual_review", "Price?") ])).label).to eq("Finish review")
    end

    it "prepares a new or waiting product again" do
      %w[new waiting].each do |state|
        expect(form_of(action(prepared(state: state)))).to eq([ "Prepare again", :post, "/admin/products/#{product.id}/preparation/run", :button ])
      end
    end

    it "prepares a ready product again, as a secondary button, where Shopify is not configured, and says when the shop is being read" do
      allow(shop).to receive(:configured?).and_return(false)
      expect(action(prepared)).to have_attributes(label: "Prepare again", primary: false, kind: :button)

      allow(shop).to receive_messages(configured?: true, busy?: true)
      expect(action(prepared)).to have_attributes(label: "the shop is being read or written\u2026", kind: :badge)
    end

    # #97: "Push & activate" is the main action wherever the section "Shop" offers it, as the button of that section's form.
    it "offers \"Push & activate\" where the section Shop offers it, as the button of its form, which names the shop, before a write step by step" do
      offer = Shopify::PushAndActivate::Offer.new(basis: instance_double(ShopPush, id: 77), digest: "d", kind: :push, refusal: nil)
      allow(shop).to receive_messages(chain_offered?: true, chain: offer, pushable?: true, preview: instance_double(ShopPush, id: 77, activation?: false, maintenance?: false))

      expect(action(prepared)).to have_attributes(label: "Push & activate in example.myshopify.com", kind: :confirm, path: "push-and-activate-form")
      expect(action(prepared, shop: instance_double(Shopify::Overview, configured?: true, busy?: false, chain_step: nil, chain_offered?: true, domain: "example.myshopify.com",
                                                                       chain: offer.with(kind: :complete))).label).to eq("Complete & activate in example.myshopify.com")
      expect(action(prepared, shop: instance_double(Shopify::Overview, configured?: true, busy?: false, chain_step: nil, chain_offered?: true, domain: "example.myshopify.com",
                                                                       chain: offer.with(kind: :activate))).label).to eq("Activate in example.myshopify.com")
    end

    it "says which step \"Push & activate\" is at while it runs, and offers nothing then" do
      allow(shop).to receive_messages(busy?: true, chain_step: [ 3, "reading the draft" ], chain_offered?: false)

      expect(action(prepared)).to have_attributes(label: "Push & activate: step 3 of 4\u2026", kind: :badge)
    end

    it "offers the dry run \"Push & activate\" says comes first: of a push after a write in doubt or a run that ended early, of the stock where the starting stock is missing; and of a push for a draft that lacks something" do
      link = instance_double(ShopProduct, created?: true)
      allow(shop).to receive_messages(link: link, activation_offered?: true, chain_next: :read)
      expect(form_of(action(prepared))).to eq([ "Read the shop (dry run)", :post, "/admin/products/#{product.id}/shop/preview", :button ])

      allow(shop).to receive_messages(chain_next: :stock)
      expect(form_of(action(prepared))).to eq([ "Check stock and prices", :post, "/admin/products/#{product.id}/shop/preview?maintain=1", :button ])

      # By the name the page's sentences use, for a product the shop lacks too.
      allow(shop).to receive_messages(link: nil, chain_next: :read)
      expect(form_of(action(prepared))).to eq([ "Read the shop (dry run)", :post, "/admin/products/#{product.id}/shop/preview", :button ])
      allow(shop).to receive_messages(chain_next: nil)
      expect(action(prepared).label).to eq("Run dry run")

      allow(shop).to receive_messages(link: link, chain_next: nil, in_the_way: [ { "code" => "draft_incomplete", "blocks" => true } ])
      expect(form_of(action(prepared))).to eq([ "Read the shop (dry run)", :post, "/admin/products/#{product.id}/shop/preview", :button ])

      allow(shop).to receive_messages(in_the_way: [ { "code" => "draft_differs", "blocks" => true } ])
      expect(form_of(action(prepared))).to eq([ "See what differs", :get, "#latest-push", :link ])

      allow(shop).to receive_messages(in_the_way: [])
      expect(action(prepared).label).to eq("Check draft for activation")
    end

    it "offers a push only where the section Shop offers it, as the link to the page that confirms it" do
      preview = instance_double(ShopPush, id: 77, activation?: false, maintenance?: false)
      allow(shop).to receive_messages(pushable?: true, preview: preview)
      expect(form_of(action(prepared))).to eq([ "Push into the shop\u2026", :get, "/admin/products/#{product.id}/shop/push?preview=77", :link ])

      allow(preview).to receive(:activation?).and_return(true)
      expect(action(prepared).label).to eq("Activate the draft\u2026")
      allow(preview).to receive_messages(activation?: false, maintenance?: true)
      expect(action(prepared).label).to eq("Write the stock and prices\u2026")
    end

    it "leaves the push of a draft under \"Step by step\" where \"Push & activate\" sends to a dry run first, and not the write of a stock dry run" do
      preview = instance_double(ShopPush, id: 77, activation?: false, maintenance?: false)
      allow(shop).to receive_messages(pushable?: true, preview: preview, chain_next: :read, link: instance_double(ShopProduct, created?: true))
      expect(action(prepared).label).to eq("Read the shop (dry run)")

      # A product the shop had is not the button's, and one the shop lacks has no draft.
      [ instance_double(ShopProduct, created?: false), nil ].each do |link|
        allow(shop).to receive(:link).and_return(link)
        expect(action(prepared).label).to eq("Push into the shop\u2026")
      end

      allow(preview).to receive(:maintenance?).and_return(true)
      allow(shop).to receive(:link).and_return(instance_double(ShopProduct, created?: true))
      expect(action(prepared).label).to eq("Write the stock and prices\u2026")
    end

    it "otherwise offers the dry run that matches: of a push for a product the shop lacks, of the activation of a draft the import created, of the stock" do
      allow(shop).to receive(:preview).and_return(instance_double(ShopPush, id: 77, activation?: false, maintenance?: false))
      expect(form_of(action(prepared))).to eq([ "Run dry run", :post, "/admin/products/#{product.id}/shop/preview", :button ])

      allow(shop).to receive_messages(link: instance_double(ShopProduct), activation_offered?: true)
      expect(form_of(action(prepared))).to eq([ "Check draft for activation", :post, "/admin/products/#{product.id}/shop/preview?activate=1", :button ])

      allow(shop).to receive(:activation_offered?).and_return(false)
      expect(form_of(action(prepared))).to eq([ "Check stock and prices", :post, "/admin/products/#{product.id}/shop/preview?maintain=1", :button ])
    end

    # #97: what stands in the way of the latest push, while that still shows the product as it is.
    it "leads to where the first blocker of the latest push is settled, before any dry run" do
      blocker = ->(code) { { "code" => code, "detail" => "\u2026", "blocks" => true } }
      allow(shop).to receive(:in_the_way).and_return([ blocker.call("shop_not_read"), blocker.call("title_in_shop"), blocker.call("franchise_not_in_shop") ])
      expect(form_of(action(prepared))).to eq([ "Decide what the shop has", :get, "#shop-has", :link ])

      allow(shop).to receive(:in_the_way).and_return([ blocker.call("stock_undecided") ])
      expect(form_of(action(prepared))).to eq([ "Open the supplier\u2019s listing", :get, "/admin/products/#{product.id}#reading", :link ])

      allow(shop).to receive(:in_the_way).and_return([ blocker.call("preparation_due") ])
      expect(form_of(action(prepared))).to eq([ "Prepare again", :post, "/admin/products/#{product.id}/preparation/run", :button ])

      # What is settled in the shop, or by reading it again, leaves the dry run.
      allow(shop).to receive(:in_the_way).and_return([ blocker.call("shop_not_read"), blocker.call("no_sales_channel"), blocker.call("preview_outdated") ])
      expect(action(prepared).label).to eq("Run dry run")

      # A write the section offers comes first all the same.
      allow(shop).to receive_messages(in_the_way: [ blocker.call("title_in_shop") ], pushable?: true, preview: instance_double(ShopPush, id: 77, activation?: false, maintenance?: false))
      expect(action(prepared).label).to eq("Push into the shop\u2026")
    end

    it "never links to a push while the section Shop does not offer one" do
      allow(shop).to receive(:preview).and_return(instance_double(ShopPush, id: 77, activation?: false, maintenance?: false))
      states = [ prepared, prepared(state: "review", reviews: [ entry("few_images_left") ]), prepared(state: "waiting"), prepared(hold: "paused") ]

      states.each { |candidate| expect(action(candidate).path.to_s).not_to include("/shop/push") }
    end
  end

  describe "#blocker_action" do
    it "names a section of the page for every code it knows, each a literal id of the tab, and words for it" do
      views = Dir[Rails.root.join("app/views/admin/preparations/*.erb")].map { |file| File.read(file) }.join
      expect(described_class::BLOCKER_WORDS.keys).to eq(described_class::BLOCKER_SECTIONS.keys)
      described_class::BLOCKER_SECTIONS.each do |code, section|
        expect(views).to include("id=\"#{section}\""), "no id #{section} for #{code}"
        expect(helper.blocker_action(product, { "code" => code })).to have_attributes(path: "##{section}", kind: :link, method: :get, label: described_class::BLOCKER_WORDS.fetch(code))
      end
    end

    it "knows no place for a code that is settled in the shop or by reading it again" do
      %w[shop_not_read skus_not_read preview_outdated product_busy no_sales_channel draft_incomplete images_not_ready chain_outdated unknown_code].each do |code|
        expect(helper.blocker_action(product, { "code" => code })).to be_nil
      end
    end

    it "leads from a draft that is not what the plan says to the push that says what differs" do
      %w[draft_differs not_a_draft].each do |code|
        expect(helper.blocker_action(product, { "code" => code })).to have_attributes(label: "See what differs", path: "#latest-push", kind: :link, method: :get)
      end
      expect(File.read(Rails.root.join("app/views/admin/preparations/_shop.html.erb"))).to include('id="latest-push"')
    end
  end

  describe "#open_points" do
    it "puts the exclusions, what a person settles, what a model found and the failed steps in their groups, and what was accepted apart" do
      accepted = entry("franchise_uncertain", "Maybe Bleach", acknowledged: true, acknowledged_by: "anna@example.com")
      found = helper.open_points(
        prepared(
          state: "review", exclusions: [ entry("not_a_statue", "A figure.") ], notes: [ entry("image_order_kept", "Kept.") ],
          reviews: [ entry("studio_missing"), entry("model_concerns", "Base looks cropped | Two figures", step: "analysis"), entry("few_images_left", "1 of 2"), accepted ]
        ),
        [ step("analysis"), step("copy", "failed", error: { "class" => "Ai::Error", "message" => "boom" }) ]
      )

      expect(found.excluded.map(&:code)).to eq(%w[not_a_statue])
      expect(found.to_settle.map(&:code)).to eq(%w[studio_missing few_images_left])
      expect(found.findings.map(&:code)).to eq(%w[model_concerns])
      expect(found.findings.first).to have_attributes(lines: [ "Base looks cropped", "Two figures" ], steps: [ "analysis" ], action: "Read findings")
      expect(found.errors.map(&:name)).to eq(%w[copy])
      expect(found.accepted.map { |point| [ point.code, point.accepted_by ] }).to eq([ [ "franchise_uncertain", "anna@example.com" ] ])
      expect(found.notes.map(&:code)).to eq(%w[image_order_kept])
      expect(found.to_settle.first).to have_attributes(words: "Studio missing", sayings: [ [ [ "The supplier names no studio." ], "Enter it in the field \"Studio / manufacturer\" and save." ] ], action: "Enter studio")
      expect(found.to_settle.last.sayings.flatten.last).to include("press \"Finish review\"")
      expect(found).to be_open
      expect(helper.open_points(prepared, [ step("analysis") ])).not_to be_any
    end
  end

  it "links a listing to Prepared data where it has a prepared product, else to Supplier data" do
    expect(helper.product_page_path(product, true)).to eq(tab)
    expect(helper.product_page_path(product, false)).to eq(helper.admin_product_path(product))
  end

  it "knows every step that asks a model" do
    asking = Rails.root.glob("app/services/imports/steps/*.rb").select { |file| file.read.include?("require_model!") }
    names = asking.map { |file| file.read[/^\s*step "([a-z_]+)"/, 1] }

    expect(names).to all(be_present)
    expect(names).to match_array(described_class::MODEL_STEPS)
    expect(described_class::MODEL_STEPS - Imports::Pipeline::STEP_NAMES).to be_empty
  end

  it "lists as a model's finding only codes docs/IMPORT.md names" do
    docs = Rails.root.join("docs/IMPORT.md").read

    described_class::AI_CODES.each { |code| expect(docs).to include("`#{code}`") }
    expect(described_class::AI_CODES - Imports::State::ACKNOWLEDGEABLE).to eq(%w[copy_refused])
  end
end
