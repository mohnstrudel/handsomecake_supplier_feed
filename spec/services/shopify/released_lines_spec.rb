require "rails_helper"

# The lines of the letters in a description the shop has (owner, 2026-12-23,
# #117: "the app shows the finished text per product, and a person releases
# it. Nothing in the shop changes by itself."; docs/SHOPIFY.md, "The lines
# of the letters in a description the shop has"), through the real push.
RSpec.describe Shopify::ReleasedLines do
  let(:by) { "anna@example.com" }
  let(:supplier) { create(:fnc_supplier) }
  let(:english) { "<p>Our own <b>words</b> &amp; more.</p>\n<ul><li>Resin</li></ul>" }
  let(:german) { "<p>Unsere eigenen Worte.</p>" }
  let(:french) { "<p>Nos propres mots.</p>" }
  let(:blocks) do
    { "en" => "Versions", "de" => "Versionen", "fr" => "Versions" }.transform_values { |heading| "\n<h4>#{heading}</h4>\n<ul>\n  <li>A: Tokomaki</li>\n  <li>B: Sufolaki</li>\n</ul>" }
  end

  attr_reader :shop

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    store_shop_values(editions: %w[A B C Combo Regular Deluxe], colours: %w[Red Blue])
    stub_openai_pipeline
  end

  # A product the shop has, with a description that says nothing of the
  # letters, in three languages. It got there by the app's own push.
  let!(:prepared) do
    prepared = prepare(supplier_listing(
      supplier: supplier, original_title: "【PRE-ORDER】Dragon Studio 1:6 Pair", franchise: "Elden Ring", character: "Pair", studio: "Dragon Studio", scale: "1:6",
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", images: 2, external_id: "pair",
      variants: [ "A: Tokomaki", "B: Sufolaki" ].each_with_index.map { |value, index| { variant_key: "v#{index}", name: value, options: { "Version" => value }, full_price: BigDecimal("300") } }
    )).prepared
    @shop = WritableShop.new(self)
    %w[A B].each { |edition| shop.entries << { "id" => "gid://shopify/Metaobject/#{edition.ord}", "handle" => edition.downcase, "displayName" => edition, "type" => "edition" } }
    Shopify::ReferenceSync.call(client: shopify_client)
    create_in_shop(prepared.reload)
    describe_in_shop
    prepared.reload
  end

  def create_in_shop(prepared)
    push(prepared, write: true)
    shop.join_group(shop.product["id"], { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" })
    prepare(prepared.reload)
  end

  def describe_in_shop(texts = { "en" => english, "de" => german, "fr" => french })
    product = shop.product
    product["descriptionHtml"] = texts["en"]
    %w[de fr].each { |locale| texts[locale] ? shop.translations[product["id"]][locale]["body_html"] = texts[locale] : shop.translations[product["id"]][locale].delete("body_html") }
    shop.outdated.clear
    shop.mutations.clear
    shopify_requests.clear
  end

  def decisions = Imports::Decisions.new(prepared.reload, by: by)
  def release! = decisions.release_version_lines(shown: Imports::VersionLineRelease.new(prepared.reload).digest)
  def push(of = prepared.reload, write: false, confirms: nil, name: by, **options)
    Shopify::Push.new(by: name, client: shopify_client(allow_mutations: write), seal: Seal::Client.new(token: nil), write: write, sleeper: ->(_) { }, **options).call(of, confirms: confirms)
  end
  # A dry run, and the write a person confirmed on it; the dry run where it
  # had nothing to send, since no write can be confirmed on that.
  def confirmed
    dry_run = push
    dry_run.steps_after_readings.any? ? push(write: true, confirms: dry_run) : dry_run
  end

  def texts = { "en" => shop.product["descriptionHtml"], **%w[de fr].index_with { |locale| shop.translations[shop.product["id"]][locale]["body_html"] } }
  def before = { "en" => english, "de" => german, "fr" => french }
  def after = before.to_h { |language, text| [ language, text + blocks.fetch(language) ] }
  def operations = shop.mutations.map(&:first)
  def step(push, name) = push.steps.detect { |entry| entry["name"] == name }
  def codes(push) = push.problems.map { |problem| problem["code"] }
  def details(push) = push.problems.map { |problem| problem["detail"] }.join(" ")
  def asked_for_description = shopify_requests.count { |body| Shopify::Document.name(body["query"]).start_with?("PushDescription") }

  describe "without a release" do
    it "neither writes nor asks for the shop's description, says nothing of it, and reads as before" do
      push
      write = push(write: true)

      expect(write).to have_attributes(status: "done")
      expect(operations).to be_empty
      expect(texts).to eq(before)
      expect(asked_for_description).to eq(0)
      expect(codes(write).grep(/version_lines|description/)).to be_empty
    end

    it "is activated and kept in stock as it was" do
      activation = push(write: true, activate: true, confirms: push(activate: true))

      expect(activation).to have_attributes(status: "done", product_status: "ACTIVE")
      expect(push(maintain: true).status).to eq("planned")
      expect(operations).to eq(%w[UpdateProduct])
      expect(asked_for_description).to eq(0)
      expect(texts).to eq(before)
    end

    it "is not written after the release was taken back" do
      release!
      decisions.withdraw_version_lines

      expect(push(write: true).status).to eq("done")
      expect(texts).to eq(before)
    end
  end

  describe "a released product" do
    before { release! }

    it "shows in the dry run the whole text of every language, and sends nothing" do
      dry_run = push

      expect(dry_run).to have_attributes(status: "planned", action: "complete")
      expect(dry_run.steps_after_readings.map { |entry| entry.values_at("name", "operation", "status") }).to eq([ %w[version_lines UpdateProduct planned], %w[version_lines_translations RegisterTranslations planned] ])
      expect(described_class.texts_of(dry_run)).to eq(after)
      expect(step(dry_run, "version_lines")["about"]["added"].keys).to eq(%w[en de fr])
      expect(operations).to be_empty
      expect(texts).to eq(before)
    end

    it "adds the block behind the shop's own words, byte for byte, in every language, and leaves none outdated" do
      write = confirmed

      expect(write).to have_attributes(status: "done")
      expect(texts).to eq(after)
      expect(shop.outdated).to be_empty
      expect(operations).to eq(%w[UpdateProduct RegisterTranslations])
      expect(shop.sent("UpdateProduct").sole).to eq("product" => { "id" => shop.product["id"], "descriptionHtml" => after["en"] })
      expect(codes(write)).not_to include("still_missing", "description_rewritten")
    end

    it "is added once: a second push finds it there" do
      confirmed
      shop.mutations.clear
      second = confirmed

      expect(second.steps_after_readings).to be_empty
      expect(operations).to be_empty
      expect(texts).to eq(after)
    end

    it "knows it again where Shopify wrote the HTML anew, says so, and adds it once" do
      shop.rewrite = ->(html) { html.gsub(/>\s+</, "><").gsub("<b>", "<strong>").gsub("</b>", "</strong>").gsub("<li>A", "<li class=\"x\">A") }
      write = confirmed
      saved = texts

      expect(write.status).to eq("done")
      expect(codes(write)).to include("description_rewritten")
      confirmed
      expect(texts).to eq(saved)
      expect(texts["en"].scan("A: Tokomaki").size).to eq(1)
    end

    it "keeps a block the import wrote with the creation" do
      describe_in_shop(before.to_h { |language, text| [ language, text + blocks[language] ] })

      expect(confirmed.steps_after_readings).to be_empty
      expect(texts).to eq(after)
    end

    it "does not replace an earlier block by a changed line, once that is released too, and says so" do
      confirmed
      decisions.correct_version_lines({ "A" => "Tokomaki, the elder" }, { "de" => { "A" => "Tokomaki, der Ältere" }, "fr" => { "A" => "Tokomaki, l'aîné" } })
      prepare(prepared.reload)
      expect(codes(push)).to include("version_lines_release_outdated")
      release!
      write = confirmed

      expect(codes(write)).to include("version_lines_in_shop")
      expect(texts).to eq(after)
    end

    it "sends nothing of lines that changed after they were released" do
      decisions.correct_version_lines("A" => "Tokomaki, the elder")
      prepare(prepared.reload)
      write = confirmed

      expect(codes(write)).to include("version_lines_release_outdated")
      expect(texts).to eq(before)
    end

    [
      "<p>Version A comes with a lamp.</p>", "<p>A: the elder<br>B: the younger</p>", "<h3>Versions</h3><p>Two.</p>", "<table><tr><td>B</td><td>with a lamp</td></tr></table>",
      "<p>The figure (A) is the elder.</p>", "<p>Option B has a lamp.</p>", "<p>The B version has a lamp.</p>", "<h4>Versions</h4><ul><li>A: Another name</li><li>B: Sufolaki</li></ul>"
    ].each do |text|
      it "leaves a text alone that names a letter or lists versions: #{text}" do
        describe_in_shop(before.merge("en" => text))
        write = confirmed

        expect(codes(write)).to include("version_lines_in_shop")
        expect(texts).to eq(before.merge("en" => text))
        expect(operations).to be_empty
      end
    end

    it "is not kept from writing by a sentence that begins with the word A" do
      describe_in_shop(before.merge("en" => "<p>A statue of resin. A version of the tale.</p>"))

      expect(confirmed.status).to eq("done")
      expect(texts["en"]).to eq("<p>A statue of resin. A version of the tale.</p>#{blocks['en']}")
    end

    it "adds nothing behind a text whose end is open" do
      [ "<p>Words</p><!-- open", "<div><p>Words</p>", "<p>Words <a href=\"" ].each do |text|
        describe_in_shop(before.merge("en" => text))

        expect(codes(confirmed)).to include("version_lines_not_added")
        expect(texts["en"]).to eq(text)
      end
    end

    it "writes only the languages the shop has the description in" do
      describe_in_shop("en" => english)

      expect(confirmed.status).to be_in(%w[done incomplete])
      expect(texts["en"]).to eq(after["en"])
    end

    describe "the other languages" do
      it "writes nothing where one is outdated already" do
        shop.outdated << [ shop.product["id"], "de", "body_html" ]
        write = confirmed

        expect(details(write)).to include("the shop's German text is outdated already")
        expect(texts).to eq(before)
      end

      it "writes nothing where the shop has one the app has no lines in, also one it does not publish" do
        ShopReference.create!(kind: "locale", handle: "nl", name: "Dutch", name_key: "dutch", shop_id: "nl", data: { "primary" => false, "published" => false }, read_at: ShopReference.maximum(:read_at))
        shop.translations[shop.product["id"]]["nl"]["body_html"] = "<p>Onze woorden.</p>"
        write = confirmed

        expect(details(write)).to include("in \"nl\" too")
        expect(texts).to eq(before)
      end

      it "writes nothing where one names a letter and the English one does not" do
        describe_in_shop(before.merge("de" => "<p>Version A hat eine Lampe.</p>"))
        write = confirmed

        expect(details(write)).to include("the shop's German text lists versions or names a letter already")
        expect(texts["en"]).to eq(english)
      end

      it "is not done where the shop took the English text alone, and the next confirmed push finishes it" do
        shop.refuse("RegisterTranslations", "Try again")
        broken = confirmed
        expect(broken.status).to eq("failed")
        expect(texts).to eq(before.merge("en" => after["en"]))
        expect(shop.outdated.size).to eq(2)

        shop.accept("RegisterTranslations")
        shop.mutations.clear
        expect(confirmed.status).to eq("done")

        expect(operations).to eq(%w[RegisterTranslations])
        expect(texts).to eq(after)
        expect(shop.outdated).to be_empty
      end

      it "does not finish it over a text somebody changed since" do
        shop.refuse("RegisterTranslations", "Try again")
        confirmed
        shop.accept("RegisterTranslations")
        shop.translations[shop.product["id"]]["de"]["body_html"] = "<p>Neue Worte.</p>"
        write = confirmed

        expect(texts["de"]).to eq("<p>Neue Worte.</p>")
        expect(texts["fr"]).to eq(after["fr"])
        expect(details(write)).to include("cannot be added to the German one")
      end

      it "registers them also where the update timed out and the shop had taken it" do
        shop.on("UpdateProduct") { raise Faraday::TimeoutError, "execution expired" }
        write = confirmed

        expect(write.status).to eq("failed")
        expect(texts).to eq(after)
        expect(shop.outdated).to be_empty
      end

      it "leaves them alone where the shop did not take the update" do
        shop.respond("UpdateProduct") { raise Faraday::TimeoutError, "execution expired" }
        write = confirmed

        expect(write.status).to eq("failed")
        expect(texts).to eq(before)
        expect(operations).to eq(%w[UpdateProduct])
      end

      it "says so where the shop accepted them and shows them as outdated" do
        shop.forget("RegisterTranslations")
        write = confirmed

        expect(write.status).to eq("incomplete")
        expect(details(write)).to include("version_lines: the de description", "version_lines: the fr description")
      end
    end

    it "is not done where a language has its lines and the shop still calls it outdated" do
      shop.on("RegisterTranslations") { shop.outdated << [ shop.product["id"], "de", "body_html" ] }
      write = confirmed

      expect(texts).to eq(after)
      expect(write.status).to eq("incomplete")
      expect(details(write)).to include("version_lines: the de description")
      expect(details(write)).not_to include("version_lines: the fr description")
    end

    describe "what the write rests on" do
      it "refuses a text that is not the one the dry run listed: nothing at all is sent" do
        dry_run = push
        shop.product["descriptionHtml"] = "<p>Edited since.</p>"
        write = push(write: true, confirms: dry_run)

        expect(write.status).to eq("blocked")
        expect(codes(write)).to include("description_changed_in_shop")
        expect(operations).to be_empty
      end

      it "refuses where a translation changed since" do
        dry_run = push
        shop.translations[shop.product["id"]]["fr"]["body_html"] = "<p>Autres mots.</p>"

        expect(codes(push(write: true, confirms: dry_run))).to include("description_changed_in_shop")
        expect(operations).to be_empty
      end

      it "looks once more right before the write" do
        dry_run = push
        read = 0
        shop.respond("PushDescription") do |variables|
          read += 1
          shop.product["descriptionHtml"] = "<p>Edited just now.</p>" if read == 2
          shopify_ok(shop.push_description(variables))
        end
        write = push(write: true, confirms: dry_run)

        expect(write.status).to eq("failed")
        expect(texts["en"]).to eq("<p>Edited just now.</p>")
        expect(operations).to be_empty
      end

      it "leaves them out where no dry run was confirmed, and where the scheduled run writes" do
        write = push(write: true)
        expect(codes(write)).to include("version_lines_not_confirmed")
        expect(write.status).to eq("done")

        name = Imports::Automation::BY
        expect(codes(push(write: true, name: name, confirms: push(name: name)))).to include("version_lines_not_confirmed")
        expect(operations).to be_empty
        expect(texts).to eq(before)
      end

      it "counts for Push & activate as a step the page did not show, where the text is another" do
        shown = push
        shop.product["descriptionHtml"] = "<p>Edited since.</p>"

        expect(Shopify::PushAndActivate.unseen(push, shown)).to eq(%w[version_lines version_lines_translations])
        expect(Shopify::PushAndActivate.unseen(shown, shown)).to be_empty
      end
    end

    it "keeps the draft from being activated until they are written, and not afterwards" do
      expect(push(activate: true).problems).to include(a_hash_including("code" => "draft_incomplete", "detail" => a_string_including("version_lines")))
      confirmed

      expect(push(activate: true).status).to eq("planned")
    end

    it "is no part of a maintenance run" do
      push(maintain: true)

      expect(asked_for_description).to eq(0)
    end

    it "is not added again once somebody took it out in Shopify, but after a new release" do
      confirmed
      describe_in_shop
      expect(details(confirmed)).to include("somebody took them out")
      expect(texts).to eq(before)

      travel_to(1.minute.from_now) do
        decisions.withdraw_version_lines
        release!
      end
      travel_to(2.minutes.from_now) { expect(confirmed.status).to eq("done") }
      expect(texts).to eq(after)
    end

    it "writes nothing where the shop's main language is not English" do
      ShopReference.where(kind: "locale").find_each { |row| row.update!(data: row.data.merge("primary" => row.handle == "de")) }

      expect(details(push)).to include("The shop's main language is de")
    end

    it "leaves a product alone that was linked to another product of the shop since" do
      prepared.shop_product.update_columns(shopify_product_id: "gid://shopify/Product/1")
      expect(Imports::VersionLineRelease.new(prepared.reload)).not_to be_holds
    end
  end
end
