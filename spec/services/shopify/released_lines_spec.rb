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
    # Created before the app wrote lines: its creation says nothing of them.
    @created = prepared.shop_pushes.pluck(:id, :steps).to_h
    prepared.shop_pushes.update_all(steps: [])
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
      expect(step(dry_run, "version_lines")["about"]["added"].keys).to eq(%w[en])
      expect(step(dry_run, "version_lines_translations")["about"]["added"].keys).to eq(%w[de fr])
      expect(Shopify::PushReport.summary(step(dry_run, "version_lines"))).to start_with("en: A: Tokomaki | B: Sufolaki, behind")
      expect(Shopify::PushReport.summary(step(dry_run, "version_lines_translations"))).to start_with("de: A: Tokomaki | B: Sufolaki; fr: A: Tokomaki | B: Sufolaki, behind")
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
      [ "<p>Words</p><!-- open", "<div><p>Words</p>", "<p>Words <a href=\"", "<p>Words</p><table><tr><td>Resin</td></tr>", "<p>Words</p><table>" ].each do |text|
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
        expect(details(write)).to include("cannot be added to the German description: it belongs to an earlier English one")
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

      it "looks once more right before the translations alone are registered" do
        shop.refuse("RegisterTranslations", "Try again")
        confirmed
        shop.accept("RegisterTranslations")
        shop.mutations.clear
        dry_run = push
        shop.respond("PushDescriptionContent") do |variables|
          shop.translations[shop.product["id"]]["de"]["body_html"] = "<p>Eben geändert.</p>"
          shopify_ok(shop.push_description_content(variables))
        end
        write = push(write: true, confirms: dry_run)

        expect(write.status).to eq("failed")
        expect(texts["de"]).to eq("<p>Eben geändert.</p>")
        expect(operations).to be_empty
      end

      it "says that the release lapsed, not that somebody changed the shop" do
        dry_run = push
        prepared.steps.where(name: "version_lines").update_all(input_fingerprint: nil)
        write = push(write: true, confirms: dry_run)

        expect(write.status).to eq("blocked")
        expect(codes(write)).to include("lines_no_longer_released")
        expect(codes(write)).not_to include("description_changed_in_shop")

        prepared.update_columns(version_lines_release: nil)
        expect(codes(push(write: true, confirms: push.tap { |row| ShopPush.where(id: row.id).update_all(steps: dry_run.steps) }.reload))).to include("lines_no_longer_released")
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
      expect(codes(confirmed)).to include("version_lines_removed")
      expect(texts).to eq(before)

      travel_to(1.minute.from_now) do
        decisions.withdraw_version_lines
        release!
      end
      travel_to(2.minutes.from_now) { expect(confirmed.status).to eq("done") }
      expect(texts).to eq(after)
    end

    # What the review of #117 found: a language gets the block once per
    # release, whatever the pushes in between looked like.
    describe "one addition per language and release" do
      def facts = prepared.reload.version_lines_release
      def explained? = Admin::UnexplainedLetters.ids.exclude?(prepared.id)
      def in_shop(locale, text) = shop.translations[shop.product["id"]][locale]["body_html"] = text
      def release_again!
        travel_to(1.minute.from_now) do
          decisions.withdraw_version_lines
          release!
        end
      end

      it "does not add the English block again that a person deleted after the translations were refused" do
        shop.refuse("RegisterTranslations", "Try again")
        confirmed
        expect(facts["done"]).to eq("en" => "there")
        shop.accept("RegisterTranslations")
        shop.product["descriptionHtml"] = english
        shop.outdated.clear
        write = confirmed

        expect(codes(write)).to include("version_lines_removed")
        expect(texts).to eq(before)
      end

      it "does not add it again after an update that timed out, whether the shop had taken it or not" do
        shop.on("UpdateProduct") { raise Faraday::TimeoutError, "execution expired" }
        confirmed
        describe_in_shop
        expect(codes(confirmed)).to include("version_lines_removed")
        expect(texts).to eq(before)

        release_again!
        shop.respond("UpdateProduct") { raise Faraday::TimeoutError, "execution expired" }
        travel_to(2.minutes.from_now) do
          confirmed
          expect(facts["done"]).to eq("en" => "sent")
          shop.mutations.clear
          expect(codes(confirmed)).to include("version_lines_removed")
          expect(operations).to be_empty
        end
      end

      it "is due again where the shop refused it: nothing was added" do
        shop.refuse("UpdateProduct", "Not now")
        confirmed
        expect(facts["done"].to_h).to be_empty
        shop.accept("UpdateProduct")

        expect(confirmed.status).to eq("done")
        expect(texts).to eq(after)
      end

      it "leaves a German text alone that a person wrote anew without the list" do
        confirmed
        in_shop("de", "<p>Neue Worte.</p>")
        write = confirmed

        expect(texts["de"]).to eq("<p>Neue Worte.</p>")
        expect(details(write)).to include("the shop's German description does not have them")
        expect(push(activate: true).status).to eq("planned")
      end

      it "does not bring back a block of the creation that was taken out after the release, but after a second one" do
        decisions.withdraw_version_lines
        prepared.decisions.where(action: "release_version_lines").delete_all
        @created.each { |id, steps| ShopPush.where(id: id).update_all(steps: steps) }
        describe_in_shop(after)
        release!
        expect(facts["done"]).to eq("en" => "sent", "de" => "sent", "fr" => "sent")
        describe_in_shop

        expect(codes(confirmed)).to include("version_lines_removed")
        expect(texts).to eq(before)

        release_again!
        travel_to(2.minutes.from_now) { expect(confirmed.status).to eq("done") }
        expect(texts).to eq(after)
      end

      it "stays in the filter, and says what to do in Shopify, where the translations were refused and the line changed since" do
        shop.refuse("RegisterTranslations", "Try again")
        confirmed
        expect(explained?).to be(false)
        shop.accept("RegisterTranslations")
        decisions.correct_version_lines({ "A" => "Tokomaki, the elder" }, { "de" => { "A" => "Tokomaki, der Ältere" }, "fr" => { "A" => "Tokomaki, l'aîné" } })
        prepare(prepared.reload)
        release!
        write = confirmed

        expect(codes(write)).to include("version_lines_in_shop")
        expect(details(write)).to include("German description: it belongs to an earlier English one", "with these lines: A: Tokomaki, der Ältere; B: Sufolaki", "French description: it belongs")
        expect(explained?).to be(false)
        expect(push(activate: true)).to have_attributes(status: "blocked")

        # A person does what the sentence says.
        new = %w[en de fr].index_with { |language| before.fetch(language) + "\n#{Imports::DescriptionHtml.versions_block(prepared.reload.version_lines_for(language), language: language)}" }
        describe_in_shop(new)
        expect(codes(confirmed).grep(/version_lines/)).to be_empty
        expect(explained?).to be(true)
        expect(push(activate: true).status).to eq("planned")
      end

      it "leaves the filter once every language has them, also where the answer was lost" do
        expect(explained?).to be(false)
        shop.on("UpdateProduct") { raise Faraday::TimeoutError, "execution expired" }
        confirmed

        expect(facts["found"]).to include("complete" => true, "lacking" => false)
        expect(explained?).to be(true)
      end

      it "keeps what the last reading found in the shop's text when the release is taken back or given anew, for that product alone" do
        confirmed
        shop.product["descriptionHtml"] = english
        push
        expect(explained?).to be(false)

        decisions.withdraw_version_lines
        expect(facts.keys).to eq(%w[read])
        expect(explained?).to be(false)
        release!
        expect(facts["done"]).to be_nil
        expect(explained?).to be(false)
        expect(decisions.withdraw_version_lines).to be(true)
        expect(decisions.withdraw_version_lines).to be_falsey

        prepared.shop_product.update_columns(shopify_product_id: "gid://shopify/Product/1")
        expect(Imports::VersionLineRelease.new(prepared.reload).letters_read).to be_nil
      end

      it "leaves the other languages to a person after a kill between the English text and them, and names their lines" do
        shop.refuse("RegisterTranslations", "Try again")
        confirmed
        shop.accept("RegisterTranslations")
        prepared.shop_pushes.where(dry_run: false).order(:id).last.delete
        write = confirmed

        expect(details(write)).to include("German description: it belongs to an earlier English one", "with these lines: A: Tokomaki; B: Sufolaki")
        expect(texts).to eq(before.merge("en" => after["en"]))
      end

      it "forgets that reading once a push without a release writes a whole description" do
        push
        decisions.withdraw_version_lines
        shop.product["descriptionHtml"] = ""
        push(write: true)

        expect(texts["en"]).to include("A: Tokomaki")
        expect(facts).to be_nil
        expect(explained?).to be(true)
      end

      it "counts a description the push wrote as a whole, where the shop had none" do
        shop.product["descriptionHtml"] = ""
        expect(confirmed.status).to eq("done")
        expect(texts["en"]).to include("A: Tokomaki")
        expect(facts["done"]).to include("en" => "there")

        shop.product["descriptionHtml"] = english
        expect(codes(confirmed)).to include("version_lines_removed")
        expect(texts["en"]).to eq(english)
      end

      it "says nothing of the German lines, which are there, after a person changed the English words" do
        confirmed
        shop.product["descriptionHtml"] = "<p>Better words.</p>#{blocks['en']}"
        %w[de fr].each { |locale| shop.outdated << [ shop.product["id"], locale, "body_html" ] }
        dry_run = push

        expect(codes(dry_run).grep(/version_lines/)).to be_empty
        expect(dry_run.steps_after_readings).to be_empty
      end
    end

    describe "an activation of a draft whose lines cannot be added" do
      def facts_found = prepared.reload.version_lines_release["found"]

      it "is refused, with the sentence that says why, until the release is taken back" do
        describe_in_shop(before.merge("en" => "<p>Version A has a lamp.</p>"))
        checked = push(activate: true)

        expect(checked.status).to eq("blocked")
        expect(checked.blockers).to contain_exactly(a_hash_including("code" => "draft_incomplete", "detail" => "The draft still lacks version_lines, and no push can add them now: a note says why."))
        expect(codes(checked)).to include("version_lines_in_shop")
        push
        expect(Shopify::PushAndActivate.offer(prepared.reload).refusal).to include("take the release back")

        decisions.withdraw_version_lines
        expect(push(activate: true).status).to eq("planned")
      end

      it "is refused where the release does not hold any more, as after \"Ask the photos\"" do
        prepared.steps.where(name: "version_lines").update_all(input_fingerprint: nil)
        checked = push(activate: true)

        expect(checked.status).to eq("blocked")
        expect(codes(checked)).to include("draft_incomplete", "version_lines_release_outdated")
      end

      it "goes on where the shop has them from its creation, and the release lapsed before anything read it" do
        describe_in_shop(after)
        prepared.steps.where(name: "version_lines").update_all(input_fingerprint: nil)

        expect(facts_found).to be_nil
        expect(push(activate: true).status).to eq("planned")
        expect(facts_found).to include("complete" => true)
      end

      it "says that another product was linked, and takes nothing found at the other one for it" do
        confirmed
        prepared.update_columns(version_lines_release: prepared.reload.version_lines_release.merge("shop_product" => "gid://shopify/Product/1", "done" => { "en" => "there" }))
        describe_in_shop(before.merge("fr" => after["fr"]))
        dry_run = push

        expect(details(dry_run)).to include("linked to another product of the shop after they were released")
        expect(prepared.reload.version_lines_release["done"]).to eq("en" => "there")
        expect(push(activate: true).status).to eq("blocked")
      end

      it "goes on where the lines are in the shop and the release lapsed later" do
        confirmed
        prepared.steps.where(name: "version_lines").update_all(input_fingerprint: nil)

        expect(push(activate: true).status).to eq("planned")
      end
    end

    it "says that nothing is added behind a text without a word, and why" do
      describe_in_shop(before.merge("en" => "<p>&nbsp;</p>"))
      write = confirmed

      expect(details(write)).to include("no word of it can be read")
      expect(texts["en"]).to eq("<p>&nbsp;</p>")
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

  describe ".names?" do
    labels = %w[A B]

    [
      "<li>A: Kim</li>", "<li>A - Kim</li>", "<p>(A) Kim</p>", "<p>a) Kim</p>", "<li><strong>A</strong> Kim</li>", "<p><b>A</b> with a lamp, a sword and a larger base</p>", "<p>A Kim<br>B Yoo</p>", "<p>A with a lamp<br>B with a sword</p>", "<p>B Yoo</p>",
      "<h4>Available Versions</h4>", "<p>Versionen:</p>", "<p>Version</p>", "<p>The A version has a lamp.</p>", "<p>the b-version</p><p>The B-version</p>", "<p>A→ Kim</p>", "<p>• A - Kim</p>",
      "<p>– B</p>", "<p>Kim Dokja - A</p>", "<p>Set A has a lamp.</p>", "<p>Price of A & B</p>", "<p>A/B</p>", "<p>The statue (1:6 (A))</p>", "<table><tr><td>Edition</td><td>B</td></tr></table>"
    ].each do |html|
      it "counts as naming: #{html}" do
        expect(described_class.names?(html, labels)).to be(true)
      end
    end

    it "counts \"A Dragon Ball statue\" where another letter has a line too, or where there is no other letter" do
      expect(described_class.names?("<p>A Dragon Ball statue<br>B Yoo statue</p>", labels)).to be(true)
      expect(described_class.names?("<p>A Dragon Ball statue</p>", %w[A])).to be(true)
      expect(described_class.names?("<p>A Dragon Ball</p>", labels)).to be(true)
    end

    [
      "<table><tr><td>Edition</td><td>300 pieces</td></tr></table>", "<dl><dt>Version</dt><dd>Limited</dd></dl>", "<p>A-grade paint.</p>", "<li>A-grade paint</li>", "<p>30 (A) x 20 (B)</p>",
      "<p>30 cm (A) × 20.5 cm (B) × 10 cm (C)</p>", "<p>A statue of resin.</p>", "<p>A version of the tale.</p>", "<p>A Queen and her dragon stand on a rock.</p>", "<p>Vitamin B12</p>", "<p>A Dragon Ball statue</p>", "<p>Edition: 300</p>"
    ].each do |html|
      it "does not count as naming: #{html}" do
        expect(described_class.names?(html, labels)).to be(false)
      end
    end
  end
end
