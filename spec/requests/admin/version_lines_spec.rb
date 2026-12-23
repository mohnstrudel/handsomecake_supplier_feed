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
      supplier: supplier, original_title: "【PRE-ORDER】Some Studio 1:6 Pair", franchise: "Elden Ring", character: "Pair", studio: "Some Studio", scale: "1:6",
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
  def fields = panel.css("input[type='text']").to_h { |input| [ input["name"], input["value"] ] }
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
      expect(panel.css("input[type='text']").map { |input| [ input["form"], input["maxlength"], input["aria-label"] ] }).to eq([
        [ "version-lines-form", "80", "What A stands for" ], [ "version-lines-form", "80", "What B stands for" ], [ "version-lines-form", "80", "What Combo stands for" ]
      ])
      expect(panel.css("label").map { |label| [ label.text, panel.at_css("##{label['for']}")["name"] ] }).to eq([
        [ "A", "version_lines[A]" ], [ "B", "version_lines[B]" ], [ "Combo", "version_lines[Combo]" ]
      ])
      expect(panel.text.squish).to include(
        "From the supplier's option “Version”: “A: Tokomaki”.",
        "Nothing says it: neither the supplier's option values nor a labelled line of its description. Write the line.",
        "From “A+B set” of the supplier's option “Version”: the letters of the set"
      )
      expect(panel.css(".origin").map { |mark| mark.text.squish }).to eq(%w[supplier derived])
      expect(panel.css(".origin-ai, .origin-locked")).to be_empty
      form = panel.at_css("form#version-lines-form")
      expect([ form["action"], form.at_css("input[name='_method']")["value"], form["data-changes-target"] ]).to eq([ save_path(product), "patch", "form" ])
      expect(page.at_css(".savebar button[form='version-lines-form']").text).to eq("Save lines")
      expect(page.css("h1").size).to eq(1)
    end

    it "is not there for a product none of whose variants holds a letter, and neither is its button of the save bar" do
      plain = listing(%w[Regular Deluxe], external_id: "plain")
      prepare(plain)
      get tab(plain)

      expect(panel).to be_nil
      expect(page.at_css("button[form='version-lines-form']")).to be_nil
    end

    it "says that the shop's description is not changed, for a product the shop has" do
      prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/7001", origin: "created", linked_by: admin.email)
      get tab(product)

      expect(panel.text.squish).to include("The shop has this product: its description there is not changed by these lines.")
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
      expect(notice_text).to eq("Line A is prepared automatically again.")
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

  it "has no GET: the two routes of the lines are PATCH only" do
    prepared
    get save_path(product)
    expect(response).to have_http_status(:not_found)
    get unlock_version_line_admin_product_preparation_path(product, label: "A")
    expect(response).to have_http_status(:not_found)
  end
end
