require "rails_helper"

# The panel "What the letters stand for" of the tab "Prepared data" (#117;
# docs/IMPORT.md, "What the letters stand for"): one field per letter the
# variants hold, a person's line locked alone, and a line handed back.
RSpec.describe "Admin version lines", type: :request do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:admin) { create(:admin_user, password: AdminHelpers::ADMIN_PASSWORD) }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[A B C Combo Regular Deluxe])
    stub_openai_pipeline("variant_options" => ->(body) { openai_variant_options(body, "A+B set" => { "combines" => [ 1, 2 ] }) })
    sign_in_admin(admin)
  end

  def listing(values, **changes)
    supplier_listing(
      supplier: supplier, original_title: "【PRE-ORDER】Some Studio 1:6 Pair Tokomaki", franchise: "Elden Ring", character: "Pair", studio: "Some Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", images: 2,
      variants: values.each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }, **changes
    )
  end

  def page = Nokogiri::HTML(response.body)
  def panel = page.at_css("section#version-lines")
  def alert_text = page.at_css("[role='alert']")&.text&.strip
  def notice_text = page.at_css("[role='status']")&.text&.strip
  def tab(product) = admin_product_preparation_path(product)
  def save_path(product) = version_lines_admin_product_preparation_path(product)
  def fields(name = "version_lines") = panel.css("input[type='text'][name^='#{name}[']").to_h { |input| [ input["name"], input["value"] ] }
  def run_queued = perform_enqueued_jobs(only: ProductPreparationJob)
  def lines(prepared) = prepared.version_lines.reload.to_h { |row| [ row.label, [ row.text, row.locked?("text") ] ] }

  let(:product) { listing([ "A: Tokomaki", "B", "A+B set" ]) }
  let(:prepared) { prepare(product).prepared.reload }

  describe "the panel" do
    it "shows a field per label with its text, where it comes from, and its origin" do
      prepared
      get tab(product)

      expect(panel.at_css("h2").text).to eq("What the letters stand for")
      expect(fields).to eq("version_lines[A]" => "Tokomaki", "version_lines[B]" => nil, "version_lines[Combo]" => "A and B")
      expect(panel.css("input[type='text'][name^='version_lines[']").map { |input| [ input["form"], input["maxlength"], input["aria-label"] ] }).to eq([
        [ "version-lines-form", "80", "What A stands for" ], [ "version-lines-form", "80", "What B stands for" ], [ "version-lines-form", "80", "What Combo stands for" ]
      ])
      expect(panel.css("label").map { |label| [ label.text, panel.at_css("##{label['for']}")["name"] ] }).to eq(%w[A B Combo].flat_map do |label|
        [ [ label, "version_lines[#{label}]" ], [ "German", "version_line_translations[de][#{label}]" ], [ "French", "version_line_translations[fr][#{label}]" ] ]
      end)
      expect(panel.text.squish).to include(
        "From the supplier's option “Version”: “A: Tokomaki”.",
        "Nothing says it: neither the supplier's option values nor a labelled line of its description. Write the line.",
        "From “A+B set” of the supplier's option “Version”: the letters of the set"
      )
      expect(panel.css(".origin").map { |mark| mark.text.squish }).to eq(%w[Supplier Rule])
      expect(panel.css(".origin-ai, .origin-locked")).to be_empty
      form = panel.at_css("form#version-lines-form")
      expect([ form["action"], form.at_css("input[name='_method']")["value"], form["data-changes-target"] ]).to eq([ save_path(product), "patch", "form" ])
      expect(page.at_css(".savebar button[form='version-lines-form']").text).to eq("Save lines")
      expect(page.css("h1").size).to eq(1)
    end

    it "marks a line read from the photos as the model's, names the photos, and lets a person change it" do
      stub_openai_pipeline("version_lines" => ->(body) { openai_version_lines(body, { "A" => "red dress", "B" => { "sets_apart" => "blue dress", "photos" => [ 1, 2 ] } }) })
      bare = listing(%w[A B], external_id: "bare")
      row = prepare(bare).prepared
      get tab(bare)

      expect(fields).to eq("version_lines[A]" => "red dress", "version_lines[B]" => "blue dress")
      expect(panel.text.squish).to include(
        "From photo #1, read by a model: “A” of the option “Version”. Check it, and change the line where it is wrong.", "From photos #1 and #2, read by a model: “B”"
      )
      expect(panel.css(".origin-ai").map { |mark| mark.text.squish }).to all(eq("Model"))
      expect(panel.css(".origin-ai")).not_to be_empty

      # Another picture came first, and one of the two is not approved any more.
      row.images.order(position: :desc).each { |image| image.update_columns(position: image.position + 1) }
      row.images.order(:position).second.update_columns(status: "excluded")
      get tab(bare)
      expect(panel.text.squish).to include("From photo #2, read by a model: “A”", "From photo #2, read by a model: “B”")
      row.images.update_all(status: "excluded")
      get tab(bare)
      expect(panel.text.squish).to include("From photos that are not approved any more, read by a model: “A”")

      patch save_path(bare), params: { version_lines: { "A" => "crimson gown", "B" => "blue dress" }, version_lines_shown: { "A" => "red dress", "B" => "blue dress" } }
      expect(lines(row)).to eq("A" => [ "crimson gown", true ], "B" => [ "blue dress", false ])
    end

    it "is not there for a product none of whose variants holds a letter, and neither is its button of the save bar" do
      plain = listing(%w[Regular Deluxe], external_id: "plain")
      prepare(plain)
      get tab(plain)

      expect(panel).to be_nil
      expect(page.at_css("button[form='version-lines-form']")).to be_nil
    end

    # Not "its description there is not changed": a product of the shop
    # without a description gets the prepared one, with its lines, when a
    # person's push completes it (Shopify::Completion).
    it "says that a description the shop has gets the lines only by a release, for a product the shop has" do
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: admin.email)
      get tab(product)

      expect(panel.text.squish).to include("The shop has this product: its description there gets these lines only if you release them below. They are not translated by the app any more, so write the German and French words yourself.")
      expect(panel.text).not_to include("its description there is not changed")
    end

    it "carries with each field what the page showed in it, in the same form" do
      prepared
      get tab(product)

      expect(panel.css("input[type='hidden'][form='version-lines-form']").to_h { |input| [ input["name"], input["value"] ] }).to eq(
        "version_lines_shown[A]" => "Tokomaki", "version_lines_shown[B]" => nil, "version_lines_shown[Combo]" => "A and B",
        **%w[A B Combo].product(%w[de fr]).to_h { |label, language| [ "version_line_translations_shown[#{language}][#{label}]", nil ] }
      )
      expect(panel.css("input[type='hidden'][form='version-lines-form']").map { |input| input["id"] }.compact).to be_empty
      expect(panel.css("input[type='checkbox']")).to be_empty
    end

    # A lettered product the step has not run for (prepared before the
    # deploy): nobody looked, so "Nothing says it" would be wrong.
    it "says that the lines are not written yet where the step never ran, and nothing else of a letter" do
      prepared.version_lines.delete_all
      prepared.steps.where(name: "version_lines").delete_all
      get tab(product)

      expect(fields.values).to eq([ nil, nil, nil ])
      expect(panel.css("p.text-xs").map { |hint| hint.text.squish }.uniq).to eq([ "Not written yet: the preparation writes the lines on its next run (“Prepare again”)." ])
      expect(panel.text).not_to include("Nothing says it")
    end

    it "says the same where the step's record is the marker of before the step, a failure or a wait" do
      record = prepared.steps.find_by!(name: "version_lines")
      prepared.version_lines.delete_all
      [ { input_fingerprint: Imports::Steps::ExplainVersions::BEFORE }, { status: "failed" }, { status: "blocked" }, { input_fingerprint: nil } ].each do |changes|
        record.update_columns(status: "succeeded", input_fingerprint: "a" * 64, **changes)
        get tab(product)

        expect(panel.text).to include("Not written yet"), changes.inspect
      end
      record.update_columns(status: "succeeded", input_fingerprint: "a" * 64)
      get tab(product)
      expect(panel.text).to include("Nothing says it")
      expect(panel.text).not_to include("Not written yet")
    end

    describe "with a person's line whose letter is on other variants than when it was written" do
      before do
        Imports::Decisions.new(prepared, by: admin.email).correct_version_lines("A" => "The elder sister")
        prepared.variants.find_by!(variant_key: "v0").update!(edition: "B")
        prepared.variants.find_by!(variant_key: "v1").update!(edition: "A")
      end

      it "says that the line is kept and not sent, and offers “Still right” in the form of the lines" do
        get tab(product)

        expect(fields["version_lines[A]"]).to eq("The elder sister")
        expect(panel.text.squish).to include(
          "Written by a person when A was on other variants than now: it is kept and not sent. Tick “Still right”, change the line, or unlock it."
        )
        box = panel.css("input[type='checkbox']").sole
        expect([ box["name"], box["value"], box["form"], box["checked"] ]).to eq([ "version_lines_keep[]", "A", "version-lines-form", nil ])
        expect([ box.parent.name, box.parent.text.squish ]).to eq([ "label", "Still right for A" ])
        expect(panel.css(".origin-locked").size).to eq(1)
      end

      it "sends the line again once the form says it is still right, and not when the form is saved without the mark" do
        same = { "A" => "The elder sister", "B" => "", "Combo" => "A and B" }
        expect(prepared.reload.version_lines_for.map(&:first)).not_to include("A")

        expect { patch save_path(product), params: { version_lines: same, version_lines_shown: same } }.not_to have_enqueued_job
        expect(prepared.reload.version_lines_for.map(&:first)).not_to include("A")

        expect { patch save_path(product), params: { version_lines: same, version_lines_shown: same, version_lines_keep: %w[A] } }.to have_enqueued_job(ProductPreparationJob)
        follow_redirect!
        expect(notice_text).to eq("Saved and locked: line A. Preparing again…")
        expect(prepared.reload.version_lines_for).to include([ "A", "The elder sister" ])
        get tab(product)
        expect(panel.css("input[type='checkbox']")).to be_empty
        expect(panel.text.squish).to include("Written by a person.")
      end

      it "takes the mark only for a label a variant holds, and only as a list of texts" do
        same = { "A" => "The elder sister" }

        [ %w[Z], "A", { "A" => "1" }, [ [ "A" ] ], nil ].each do |keep|
          patch save_path(product), params: { version_lines: same, version_lines_shown: same, version_lines_keep: keep }.compact

          expect(response).to redirect_to(admin_product_preparation_path(product, anchor: "version-lines")), keep.inspect
        end
        # A bare text names one label, as a list of one does.
        expect(prepared.decisions.where(action: "correct_version_lines").count).to eq(2)
      end
    end

    it "is disabled while the product is being prepared" do
      prepared.update_columns(run_requested_at: Time.current)
      get tab(product)

      expect(panel.at_css("fieldset")["disabled"]).to be_present
      expect(panel.at_css("form#version-lines-form input[type='submit']")["disabled"]).to be_present
    end

    it "escapes a line and the supplier's words" do
      prepared.version_lines.find_by!(label: "A").update!(text: "<script>alert(1)</script>", details: { "option" => "<b>Version</b>", "value" => "<i>A</i>" })
      get tab(product)

      expect(panel.css("script, b, i")).to be_empty
      expect(fields["version_lines[A]"]).to eq("<script>alert(1)</script>")
    end
  end

  describe "saving the lines" do
    it "locks each line that changed, alone, logs the decision and prepares again; the line stays" do
      prepared
      expect { patch save_path(product), params: { version_lines: { "A" => "Tokomaki", "B" => " Sufolaki,  the younger ", "Combo" => "A and B" } } }
        .to have_enqueued_job(ProductPreparationJob)

      expect(response).to redirect_to(admin_product_preparation_path(product, anchor: "version-lines"))
      follow_redirect!
      expect(notice_text).to eq("Saved and locked: line B. Preparing again…")
      run_queued

      expect(lines(prepared)).to eq("A" => [ "Tokomaki", false ], "B" => [ "Sufolaki, the younger", true ], "Combo" => [ "A and B", false ])
      expect(prepared.reload.locked_fields).to be_empty
      expect(prepared.decisions.sole).to have_attributes(action: "correct_version_lines", decided_by: admin.email, details: { "labels" => %w[B] })
      expect(prepared.notes.map { |note| note["code"] }).not_to include("version_lines_missing")

      get tab(product)
      expect(panel.css(".origin-locked").size).to eq(1)
      expect(panel.text.squish).to include("Written by a person.")
      unlock = panel.at_css("form[action*='version_lines/unlock']")
      expect(unlock["action"]).to eq(unlock_version_line_admin_product_preparation_path(product, label: "B"))
    end

    it "changes and queues nothing when the form is saved as it was" do
      prepared
      expect { patch save_path(product), params: { version_lines: { "A" => "Tokomaki", "B" => "", "Combo" => "A and B" } } }.not_to have_enqueued_job

      follow_redirect!
      expect(notice_text).to eq("Nothing was changed.")
      expect(prepared.decisions).to be_empty
    end

    # A tab older than a run: the page showed the line the preparation has
    # since replaced. Saving another line locks only that one.
    it "locks only what differs from what the page showed, whatever a run wrote since" do
      prepared.version_lines.find_by!(label: "A").update!(text: "Tokomaki the Elder")
      shown = { "A" => "Tokomaki", "B" => "", "Combo" => "A and B" }

      patch save_path(product), params: { version_lines: shown.merge("B" => "Sufolaki"), version_lines_shown: shown }

      expect(lines(prepared)).to eq("A" => [ "Tokomaki the Elder", false ], "B" => [ "Sufolaki", true ], "Combo" => [ "A and B", false ])
      expect(prepared.decisions.sole.details).to eq("labels" => %w[B])
      # Without what the page showed, a field is compared with the row, as before.
      patch save_path(product), params: { version_lines: { "A" => "Tokomaki" } }
      expect(lines(prepared)["A"]).to eq([ "Tokomaki", true ])
    end

    it "takes what the page showed only for a label a variant holds, and anything else for nothing" do
      prepared
      [ "text", [ "A" ], { "Z" => "x" }, { "A" => [ "x" ] } ].each do |shown|
        expect { patch save_path(product), params: { version_lines: { "A" => "Tokomaki", "B" => "" }, version_lines_shown: shown } }.not_to have_enqueued_job, shown.inspect
      end
      expect(prepared.decisions).to be_empty
    end

    it "refuses a line of more than 80 characters and saves nothing of the form" do
      prepared
      expect { patch save_path(product), params: { version_lines: { "A" => "T" * 81, "B" => "Sufolaki" } } }.not_to have_enqueued_job

      follow_redirect!
      expect(alert_text).to eq("Line A: at most 80 characters (it has 81).")
      expect(lines(prepared)).to eq("A" => [ "Tokomaki", false ], "Combo" => [ "A and B", false ])
    end

    it "ignores a label no variant holds, and anything that is no text" do
      prepared
      patch save_path(product), params: { version_lines: { "Z" => "Nobody", "Exclusive" => "Extra", "A" => { "x" => "y" } }, other: "1" }

      follow_redirect!
      expect(notice_text).to eq("Nothing was changed.")
      expect(lines(prepared).keys).to eq(%w[A Combo])
    end

    it "says so when another process is working on the product, and changes nothing" do
      prepared
      allow_any_instance_of(Imports::Decisions).to receive(:correct_version_lines).and_raise(Imports::Busy, "The product is being prepared right now. Try again in a moment.")
      patch save_path(product), params: { version_lines: { "B" => "Sufolaki" } }

      expect(response).to redirect_to(admin_product_preparation_path(product, anchor: "version-lines"))
      follow_redirect!
      expect(alert_text).to eq("The product is being prepared right now. Try again in a moment.")
    end

    it "does not reach another product, and needs a prepared product" do
      prepared
      fresh = listing([ "A: Other" ], external_id: "fresh")
      patch save_path(fresh), params: { version_lines: { "A" => "Changed" } }

      follow_redirect!
      expect(alert_text).to eq("This product has not been prepared yet.")
      expect(lines(prepared)["A"]).to eq([ "Tokomaki", false ])
    end
  end

  describe "handing a line back" do
    it "unlocks it, logs it, and the next run writes the supplier's words again" do
      prepared
      Imports::Decisions.new(prepared, by: admin.email).correct_version_lines("A" => "Mine")

      expect { patch unlock_version_line_admin_product_preparation_path(product, label: "A") }.to have_enqueued_job(ProductPreparationJob)
      follow_redirect!
      expect(notice_text).to eq("Line A is written by the app again.")
      run_queued

      expect(lines(prepared)["A"]).to eq([ "Tokomaki", false ])
      expect(prepared.decisions.order(:id).last.action).to eq("unlock_version_line")
    end

    it "changes nothing for a line that is not locked, an unknown label or none" do
      prepared
      [ { label: "A" }, { label: "Z" }, {}, { label: [ "A" ] } ].each do |params|
        expect { patch unlock_version_line_admin_product_preparation_path(product), params: params }.not_to have_enqueued_job
        follow_redirect!
        expect(notice_text).to eq("Nothing was changed.")
      end
      expect(prepared.decisions).to be_empty
    end
  end

  # A name, a letter without a line and the letters of a set; and a line
  # that is words and no name (#117, the plan's part 3).
  describe "the lines in the other languages" do
    let(:product) { listing([ "A: with cape", "B: Messmer" ]) }

    before do
      words = { "with cape" => { "de" => "mit Umhang", "fr" => "avec cape" } }
      stub_openai_pipeline("translation" => ->(body) { openai_translation(body, words) })
      prepared
    end

    def run_queued = with_env("IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY) { super }
    def german = fields("version_line_translations[de]")
    def in_german = prepared.reload.version_lines_for("de").to_h
    # As the page posts them: with the English lines beside them.
    def save(translations, **params)
      english = prepared.reload.version_lines.to_h { |row| [ row.label, row.text.to_s ] }
      patch(save_path(product), params: { version_line_translations: translations, version_lines_shown: english, **params, version_lines: english.merge(params[:version_lines].to_h) })
    end

    it "are a field each: the translation with its star, or empty with what the shop gets in grey" do
      get tab(product)

      expect(german).to eq("version_line_translations[de][A]" => "mit Umhang", "version_line_translations[de][B]" => nil)
      inputs = panel.css("input[type='text'][name^='version_line_translations[']")
      expect(inputs.map { |input| [ input["form"], input["maxlength"] ] }.uniq).to eq([ [ "version-lines-form", "80" ] ])
      expect(inputs.map { |input| [ input["aria-label"], input["placeholder"] ] }).to eq([
        [ "What A stands for, German", "mit Umhang" ], [ "What A stands for, French", "avec cape" ], [ "What B stands for, German", "Messmer" ], [ "What B stands for, French", "Messmer" ]
      ])
      expect(panel.css(".origin-ai").size).to eq(2)
      expect(panel.text.squish).to include("Translated with the description.", "Empty: as shown in grey.", "A name stays as it is in every language; other words are translated with the description once model work is on.")
      expect(panel.css("input[type='checkbox']")).to be_empty
    end

    it "show the letters of a set as each language joins them" do
      stub_openai_pipeline("variant_options" => ->(body) { openai_variant_options(body, "A+B set" => { "combines" => [ 1, 2 ] }) })
      set = listing([ "A: Tokomaki", "B", "A+B set" ], external_id: "set")
      prepare(set)
      get tab(set)

      expect(panel.at_css("input[name='version_line_translations[de][Combo]']")["placeholder"]).to eq("A und B")
      expect(panel.at_css("input[name='version_line_translations[fr][Combo]']")["placeholder"]).to eq("A et B")
      # B has no line: nothing to translate, and nothing said about it.
      expect(panel.at_css("input[name='version_line_translations[de][B]']")["placeholder"]).to be_nil
    end

    it "are saved and locked alone, by language, and stay through the next run" do
      expect { save({ "de" => { "A" => "mit rotem  Umhang", "B" => "" }, "fr" => { "A" => "avec cape" } }) }.to have_enqueued_job(ProductPreparationJob)
      follow_redirect!
      expect(notice_text).to eq("Saved and locked: line A (German). Preparing again…")
      run_queued

      expect(in_german).to eq("A" => "mit rotem Umhang", "B" => "Messmer")
      expect(prepared.version_lines.find_by!(label: "A").locked_fields).to eq(%w[translation_de])
      get tab(product)
      expect(panel.css(".origin-locked").size).to eq(1)
      expect(panel.at_css("form[action*='version_lines/unlock']")["action"]).to eq(unlock_version_line_admin_product_preparation_path(product, label: "A", language: "de"))
    end

    it "are handed back alone, by language, and translated again" do
      save({ "de" => { "A" => "mit rotem Umhang" } })
      run_queued

      expect { patch unlock_version_line_admin_product_preparation_path(product, label: "A", language: "de") }.to have_enqueued_job(ProductPreparationJob)
      follow_redirect!
      expect(notice_text).to eq("Line A (German) is written by the app again.")
      run_queued
      expect(in_german["A"]).to eq("mit Umhang")

      [ "it", "fr", "" ].each do |language|
        patch unlock_version_line_admin_product_preparation_path(product, label: "A", language: language)
        follow_redirect!
        expect(notice_text).to eq("Nothing was changed."), language
      end
    end

    it "lock nothing that is as the page showed it, whatever a run wrote since" do
      shown = { "de" => { "A" => "an older text" } }
      expect { save(shown, version_line_translations_shown: shown) }.not_to have_enqueued_job
      expect(prepared.decisions).to be_empty
    end

    it "are refused when too long, with nothing of the form saved, and ignored where they are no texts of a label and a language" do
      expect { save({ "de" => { "A" => "T" * 81 } }, version_lines: { "B" => "Changed" }) }.not_to have_enqueued_job
      follow_redirect!
      expect(alert_text).to eq("Line A (German): at most 80 characters (it has 81).")

      [ "text", [ "de" ], { "de" => "text" }, { "it" => { "A" => "x" } }, { "de" => { "Z" => "x" } }, { "de" => { "A" => { "x" => "y" } } } ].each do |translations|
        expect { save(translations) }.not_to have_enqueued_job, translations.inspect
        follow_redirect!
        expect(notice_text).to eq("Nothing was changed."), translations.inspect
      end
      expect(prepared.decisions).to be_empty
    end

    it "of a person are kept and not sent once the English line is another, until the form says they still fit" do
      save({ "de" => { "A" => "mit rotem Umhang" } })
      save({}, version_lines: { "A" => "with a red cape" })
      run_queued
      expect(in_german["A"]).to eq("with a red cape")

      get tab(product)
      expect(german["version_line_translations[de][A]"]).to eq("mit rotem Umhang")
      expect(panel.text.squish).to include("Written by a person for another English line than there is now: it is kept and not sent.")
      box = panel.css("input[type='checkbox']").sole
      expect([ box["name"], box["value"], box["form"], box["checked"], box.parent.text.squish ]).to eq([ "version_lines_keep[]", "A/de", "version-lines-form", nil, "Still right for A in German" ])

      same = { "de" => { "A" => "mit rotem Umhang" } }
      expect { save(same, version_line_translations_shown: same) }.not_to have_enqueued_job
      save(same, version_line_translations_shown: same, version_lines_keep: %w[A/de])
      expect(in_german["A"]).to eq("mit rotem Umhang")
    end
  end

  # A page older than a run or another tab's save (review of 2026-12-24).
  describe "a line in another language beside an English line that is another by now" do
    let(:product) { listing([ "A: with cape", "B: Messmer" ]) }
    let(:shown) { { "A" => "with cape", "B" => "Messmer" } }

    before do
      stub_openai_pipeline("translation" => ->(body) { openai_translation(body, "with cape" => { "de" => "mit Umhang", "fr" => "avec cape" }) })
      prepared.version_lines.find_by!(label: "A").update!(text: "with a red cape")
    end

    def stale(**params) = patch(save_path(product), params: { version_lines: shown, version_lines_shown: shown, **params })
    def german = panel.at_css("input[name='version_line_translations[de][A]']")

    it "is refused with what was typed in its field, the English line there is now beside it, and the other fields are saved" do
      stale(version_lines: shown.merge("B" => "Messmer, the elder"), version_line_translations: { "de" => { "A" => "mit rotem Umhang" }, "fr" => { "A" => "avec cape rouge" } })

      expect(response).to have_http_status(:unprocessable_content)
      expect(alert_text).to eq(
        "Not saved: lines A (German) and A (French). The English line changed after you opened the page. " \
        "Your words are still in the field. Compare them with the new English line, then save again."
      )
      expect(notice_text).to eq("Saved and locked: line B. The product is prepared again with the next save.")
      expect(german["value"]).to eq("mit rotem Umhang")
      expect(german["aria-invalid"]).to eq("true")
      expect(panel.at_css("##{german['aria-describedby']}").text).to eq("Not saved: the English line changed after the page was loaded.")
      expect(panel.at_css("input[name='version_line_translations[fr][A]']")["value"]).to eq("avec cape rouge")
      expect(fields).to eq("version_lines[A]" => "with a red cape", "version_lines[B]" => "Messmer, the elder")
      # What the page shows there now is what the next save starts from, so that the words count as typed.
      expect(panel.at_css("input[name='version_line_translations_shown[de][A]']")["value"]).to be_blank
      expect(page.at_css("[data-controller~='refresh']")).to be_nil
      # The words are unsaved, and the page says so to its script: leaving asks (changes_controller.js).
      expect(page.css("form[data-refused]").map { |form| form["id"] }).to eq([ "version-lines-form" ])
      get tab(product)
      expect(page.css("form[data-refused]")).to be_empty
      expect(lines(prepared)).to eq("A" => [ "with a red cape", false ], "B" => [ "Messmer, the elder", true ])
      expect(prepared.version_lines.find_by!(label: "A").locked_fields).to be_empty
      expect(prepared.reload.version_lines_for("de").to_h["A"]).to eq("with a red cape")
    end

    it "is saved from that page then" do
      stale(version_line_translations: { "de" => { "A" => "mit rotem Umhang" } })
      expect(page.at_css(".flash-notice")&.text.to_s).not_to include("Saved")
      form = panel.css("input[name]").reject { |input| input["type"] == "checkbox" || !input["name"].start_with?("version_line") }.map { |input| [ input["name"], input["value"].to_s ] }
      patch save_path(product), params: Rack::Utils.parse_nested_query(form.map { |name, value| "#{CGI.escape(name)}=#{CGI.escape(value)}" }.join("&"))

      follow_redirect!
      expect(notice_text).to eq("Saved and locked: line A (German). Preparing again…")
      expect(prepared.reload.version_lines_for("de").to_h["A"]).to eq("mit rotem Umhang")
    end

    it "hands the English line it was written for to the decision, which asks again under the lock" do
      expect_any_instance_of(Imports::Decisions).to receive(:correct_version_lines).with({}, { "de" => { "A" => "mit rotem Umhang" } }, { "A" => "with a red cape" }).and_call_original
      now = shown.merge("A" => "with a red cape")
      stale(version_lines: now, version_lines_shown: now, version_line_translations: { "de" => { "A" => "mit rotem Umhang" } })

      expect(response).to redirect_to(admin_product_preparation_path(product, anchor: "version-lines"))
    end

    it "stays on the page while the product is prepared: the page does not load itself anew under the words" do
      prepared.update_columns(run_requested_at: Time.current)
      get tab(product)
      expect(page.at_css("[data-controller~='refresh']")).to be_present

      stale(version_line_translations: { "de" => { "A" => "mit rotem Umhang" } })
      expect(german["value"]).to eq("mit rotem Umhang")
      expect(page.at_css("[data-controller~='refresh']")).to be_nil
    end

    it "is refused with “Still right” too" do
      row = prepared.version_lines.find_by!(label: "A")
      row.correct("translation_de" => { "text" => "mit Kapuze", "of" => "with hood" })
      row.save!
      same = { "de" => { "A" => "mit Kapuze" } }
      stale(version_line_translations: same, version_line_translations_shown: same, version_lines_keep: %w[A/de])

      expect(response).to have_http_status(:unprocessable_content)
      expect(row.reload.translations.dig("de", "of")).to eq("with hood")
      expect(prepared.decisions).to be_empty
    end

    it "escapes what was typed" do
      stale(version_line_translations: { "de" => { "A" => "<b>mit</b>" } })
      expect(panel.css("b")).to be_empty
      expect(german["value"]).to eq("<b>mit</b>")
    end
  end

  it "has no GET: the two routes of the lines are PATCH only" do
    prepared
    get save_path(product)
    expect(response).to have_http_status(:not_found)
    get unlock_version_line_admin_product_preparation_path(product, label: "A")
    expect(response).to have_http_status(:not_found)
  end
end
