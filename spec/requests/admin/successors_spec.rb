require "rails_helper"

# A successor listing in the admin interface (docs/IMPORT.md, "A successor
# listing"): the panel on the pages of both listings, the three decisions,
# and the list of prepared products.
RSpec.describe "Admin successor listings", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:admin) { create(:admin_user, email: "owner@example.com", password: AdminHelpers::ADMIN_PASSWORD) }
  let!(:old) { closed_preorder(supplier: supplier, files: %w[front back side top]) }
  let!(:fresh) { new_listing(supplier: supplier, files: %w[front back other]) }
  let!(:candidate) do
    evidence = Imports::Successors::Evidence.call(old, fresh).to_h
    SuccessorCandidate.create!(
      prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product, evidence: evidence,
      basis: Imports::Successors::Rule.predecessors(fresh).sole.basis, reasons: %w[switch_off],
      answer: { "result" => "answered", "prompt_version" => "1", "model" => "gpt-6-luna", "photos" => { "old" => 3, "new" => 3 }, "cached" => false,
                "same_statue" => "yes", "likelihood" => 93, "differences" => [ { "aspect" => "base", "detail" => "A rock in place of a pillar." } ] }
    )
  end

  before { sign_in_admin(admin) }

  attr_reader :shop

  # With an argument it is the stand-in shop's (ShopifyHelpers#page).
  def page(*nodes) = nodes.empty? ? Nokogiri::HTML(response.body) : super
  def panel = page.at_css("#successor-#{candidate.id}")
  def notice_text = page.at_css("[role='status']")&.text&.strip
  def alert_text = page.at_css("[role='alert']")&.text&.strip
  def tab(product) = admin_product_preparation_path(product)
  def queued = enqueued_jobs.select { |job| job["job_class"] == "ProductPreparationJob" }.map { |job| job["arguments"].first }

  describe "the panel" do
    it "shows the proposal on the new listing's page: the other product, the rule, the photos, the model, and the two buttons" do
      get tab(fresh.supplier_product)

      text = panel.text.squish
      expect(text).to include("A successor listing", "proposed", "prepared product #{old.id}", "studio Singularity Studio, character Messmer", "Regular / 1:6")
      expect(text).to include("2 identical, 0 similar (of 4 approved of the product of the shop and 3 of the new listing)", "carry a join on identical photos")
      expect(text).to include("yes, likelihood 93, differences: base (A rock in place of a pillar.)", "IMPORT_JOIN_SUCCESSORS is off")
      expect(panel.css("a").map { |link| link["href"] }).to include(tab(old.supplier_product))
      expect(panel.css("form").map { |form| form["action"] }).to contain_exactly(
        "/admin/products/#{fresh.supplier_product.id}/preparation/successors/#{candidate.id}/join",
        "/admin/products/#{fresh.supplier_product.id}/preparation/successors/#{candidate.id}/refusal"
      )
      # The two identical pairs side by side, approved images at the supplier's URLs.
      expect(panel.css("img").map { |image| image["src"] }).to eq(
        [ old.images[0], fresh.images[0], old.images[1], fresh.images[1] ].map { |image| image.product_image.original_url }
      )
    end

    it "shows the proposal on the page of the product of the shop, and approved images only" do
      old.images.first.update!(status: "excluded", reviewed_status: "excluded", reasons: [ "exposed_genitals" ])
      fresh.images.second.update!(status: "manual_review", reviewed_status: "manual_review")

      get tab(old.supplier_product)

      expect(panel.text.squish).to include("may be the successor of this product's closed pre-order")
      shown = panel.css("img").map { |image| image["src"] }
      expect(shown).not_to include(old.images.first.product_image.original_url, fresh.images.second.product_image.original_url)
      expect(shown).to eq((old.images.drop(1).first(3) + [ fresh.images.first, fresh.images.last ]).map { |image| image.product_image.original_url })
    end

    it "reads a row without how the old listing is known as a pre-order's, and one without a title as not compared yet" do
      basis = candidate.basis.deep_dup
      basis["former_listing"].delete("known_as")
      candidate.update!(basis: basis)

      get tab(old.supplier_product)
      expect(panel.text.squish).to include("may be the successor of this product's closed pre-order", "a pre-order by its title", "The title not compared yet")

      get tab(fresh.supplier_product)
      expect(panel.text.squish).to include("a product of the shop whose pre-order, listing #{old.supplier_product.id} (gone), closed")
    end

    # #68: a listing in stock the supplier replaced with a new one.
    describe "of a listing that is gone or discontinued" do
      let!(:old) { closed_in_stock(supplier: supplier, files: %w[front back side top]) }

      it "says so on both pages and after a join" do
        expect(candidate.basis.dig("former_listing", "known_as")).to eq("gone")

        get tab(old.supplier_product)
        text = panel.text.squish
        expect(text).to include("may be the successor of this product's listing #{old.supplier_product.id} (gone).", "a listing that is gone")
        expect(text).not_to include("pre-order")

        get tab(fresh.supplier_product)
        expect(panel.text.squish).to include("a product of the shop whose listing #{old.supplier_product.id} (gone) is no longer offered.")
        expect(panel.text.squish).not_to include("pre-order")

        Imports::Decisions.new(old, by: admin.email).join_successor(candidate)
        get tab(candidate.product)
        expect(panel.text.squish).to include("in place of listing #{candidate.former_product_id}, which is gone.")
      end

      it "says that a discontinued listing is shown as discontinued" do
        old.supplier_product.update!(delisted_at: nil)
        candidate.update!(basis: Imports::Successors::Rule.predecessors(fresh.reload).sole.basis)

        get tab(old.supplier_product)
        expect(panel.text.squish).to include("(discontinued).", "a listing shown as discontinued")

        Imports::Decisions.new(old, by: admin.email).join_successor(candidate)
        get tab(candidate.product)
        expect(panel.text.squish).to include("which the supplier shows as discontinued.")
      end
    end

    it "shows what the titles say, in each of its forms" do
      {
        { "carries" => true, "left" => { "old" => [ "led" ], "new" => [ "led" ] }, "named" => { "old" => true, "new" => true } } =>
          "The title the same apart from the listing's state, the studio and the character: it carries a join",
        { "carries" => false, "left" => { "old" => %w[deluxe led], "new" => %w[1:6 led] }, "named" => { "old" => true, "new" => true } } =>
          "The title differs: the product's listing also says deluxe; the new listing also says 1:6",
        { "carries" => false, "left" => { "old" => [ "led" ], "new" => [ "led" ] }, "named" => { "old" => true, "new" => false } } =>
          "The title one title does not name the character"
      }.each do |title, line|
        candidate.update!(evidence: candidate.evidence.merge("title" => title.merge("version" => "1")))
        get tab(fresh.supplier_product)
        expect(panel.text.squish).to include(line)
      end

      candidate.update!(evidence: candidate.evidence.except("title"))
      get tab(fresh.supplier_product)
      expect(panel.text.squish).to include("The title not compared yet")
    end

    it "says that a join rests on the same title" do
      candidate.update!(status: "joined", carried_by: "same_title", decided_by: Imports::Successors::AUTOMATIC, decided_at: Time.current)

      get tab(old.supplier_product)

      expect(panel.text.squish).to include("Joined by the import itself on the same title.")
    end

    it "is not shown for a proposal that was refused or lapsed" do
      candidate.update!(status: "lapsed")

      get tab(fresh.supplier_product)

      expect(panel).to be_nil
    end
  end

  # #71 (owner, 2026-12-14): a pause or an exclusion of either listing ends a proposal.
  describe "a lapsed proposal" do
    it "follows the pause on the new listing's page, and is one paragraph on both pages, with why, without photos or buttons" do
      patch hold_admin_product_preparation_path(fresh.supplier_product, state: "pause")

      expect(candidate.reload).to have_attributes(status: "lapsed", lapse_reason: "listing_paused")
      follow_redirect!
      expect(notice_text).to include("Paused")
      expect(panel.text.squish).to include("A successor listing lapsed", "The proposal of this listing as the successor of prepared product #{old.id}",
                                           "a person paused the new listing", "The stock of the shop's product no longer waits for it",
                                           "proposes it again if the two listings still fit together")
      expect(panel.css("form, img")).to be_empty
      expect(panel.css("a").map { |link| link["href"] }).to eq([ tab(old.supplier_product) ])

      get tab(old.supplier_product)
      expect(panel.text.squish).to include("The proposal of listing #{fresh.supplier_product.id} as the successor of this product", "a person paused the new listing")
      expect(panel.css("form, img")).to be_empty
    end

    it "follows the exclusion on the page of the product of the shop" do
      patch hold_admin_product_preparation_path(old.supplier_product, state: "exclude")

      expect(candidate.reload).to have_attributes(status: "lapsed", lapse_reason: "product_excluded")
      get tab(fresh.supplier_product)
      expect(panel.text.squish).to include("a person excluded the product of the shop")
    end
  end

  describe "a join" do
    it "joins on the product of the shop, queues its preparation, and shows what the join rests on with its undo" do
      post join_successor_admin_product_preparation_path(fresh.supplier_product, candidate_id: candidate.id)

      expect(response).to redirect_to(tab(fresh.supplier_product))
      expect(candidate.reload).to have_attributes(status: "joined", carried_by: "person", decided_by: admin.email)
      expect(fresh.reload.hold).to eq("joined")
      expect(queued).to eq([ old.id ])

      follow_redirect!
      expect(notice_text).to include("Joined. The product of the shop now follows the new listing")
      expect(page.text.squish).to include("Key #{old.import_key}")
      expect(panel.text.squish).to include("joined", "This product reads listing #{candidate.product_id}", "Joined by owner@example.com on a person's decision")
      expect(panel.css("form").map { |form| form["action"] }).to eq([ "/admin/products/#{candidate.product_id}/preparation/successors/#{candidate.id}/join" ])
      expect(panel.at_css("form input[name='_method']")["value"]).to eq("delete")
    end

    it "is undone on the product of the shop's page, and both products are prepared again" do
      Imports::Decisions.new(old, by: admin.email).join_successor(candidate)

      delete undo_join_admin_product_preparation_path(old.reload.supplier_product, candidate_id: candidate.id)

      expect(candidate.reload).to have_attributes(status: "refused", decided_by: admin.email)
      expect(fresh.reload).to have_attributes(hold: nil, supplier_product: candidate.product)
      expect(queued).to contain_exactly(old.id, fresh.id)
      follow_redirect!
      expect(notice_text).to include("Undone. The product of the shop follows its old listing again")
    end

    it "says why it cannot be made, and changes nothing" do
      old.update!(hold: "paused")

      post join_successor_admin_product_preparation_path(fresh.supplier_product, candidate_id: candidate.id)
      follow_redirect!

      expect(alert_text).to include("on hold")
      expect([ candidate.reload.status, fresh.reload.hold, queued ]).to eq([ "open", nil, [] ])
    end
  end

  # #170 (owner, 2026-12-29): nobody prepared it, so a person says which variant is which.
  describe "of a product that was taken in for its stock" do
    let!(:old) { taken_in_with_preorder(supplier: supplier, variants: { "mira-a" => { "Version" => "A" }, "mira-b" => { "Version" => "B" } }) }
    let!(:fresh) { returned_in_stock(supplier: supplier, variants: [ { key: "x1", scale: "1:6", edition: "Regular", options: { "Version" => "Standard" } }, { key: "x2", scale: "1:6", edition: "Deluxe", options: { "Version" => "Deluxe" } } ]) }
    let!(:candidate) do
      SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product, reasons: %w[incomplete chose_another],
                                 basis: Imports::Successors::Rule.predecessors(fresh).sole.basis, evidence: evidence)
    end

    def evidence = Imports::Successors::Evidence.call(old.reload, fresh.reload).to_h.merge("title" => Imports::Successors::Titles.call(old.supplier_product, fresh.supplier_product).to_h)
    def form = panel.at_css("form#successor-pairs-#{candidate.id}")
    def row_of(sku) = old.shop_product.shop_variants.find_by!(sku: sku).prepared_variant
    def join(pairs) = post(join_successor_admin_product_preparation_path(old.supplier_product, candidate_id: candidate.id), params: { pairs: pairs })

    it "shows both side by side on both pages: the shop's pictures and the new listing's photos, and why the import does not join" do
      [ old, fresh ].each do |side|
        get tab(side.supplier_product)

        text = panel.text.squish
        expect(text).to include("0 identical, 3 similar (of 3 pictures the shop shows of the product and 3 of the new listing)", "they carry a join on similar photos", "The title the same apart from")
        expect(text).to include("not asked: this product was taken in for its stock, so it has no approved photo to show", "#1 in the shop and #1: similar, 2 of 64 bits apart")
        expect(text).to include("no variant pair; no pair for A and B of the old listing, and none for Regular · 1:6 and Deluxe · 1:6 of the new one", "a person chose another listing", "Another statue")
        expect(panel.css("img").map { |image| image["src"] }).to eq(ShopPicture.order(:position).zip(fresh.images.order(:position)).flat_map { |picture, image| [ picture.url, image.product_image.original_url ] })
        expect(panel.css("form").map { |one| one["action"].split("/").last }).to eq(%w[join refusal])
      end
      expect(panel.text.squish).to include("(Made-up Saga - Mira | by Nimbus Studio), a product of the shop whose pre-order")
    end

    it "shows none of the shop's pictures from another address, and says so where none was read" do
      ShopPicture.update_all(url: "https://elsewhere.example.com/a.jpg")
      get tab(old.supplier_product)
      expect(panel.css("img").map { |image| image["src"] }).to eq(fresh.images.order(:position).map { |image| image.product_image.original_url })

      ShopPicture.delete_all
      candidate.update!(evidence: evidence)
      get tab(old.supplier_product)
      expect(panel.text.squish).to include("No picture of it was read yet.", "of 0 pictures the shop shows")
    end

    # The variants of the product itself are told: a person looks at what is left over, on the side that has it.
    it "names the variants that are left over, on the side that has them" do
      store_shop_values(editions: %w[Regular Deluxe Exclusive])
      says = lambda do |words|
        words.each_with_index { |word, index| old.supplier_product.variants.find_by!(variant_key: "old-#{index}").update!(options: { "Version" => word }, name: word) }
        candidate.update!(basis: Imports::Successors::Rule.predecessors(fresh.reload).sole.basis)
        get tab(old.supplier_product)
        panel.at_css("dd").text.squish
      end
      expect(says.call([ "Regular", "Version B" ])).to include("Regular / 1:6; no pair for Version B of the old listing, and none for Deluxe · 1:6 of the new one; a pre-order")

      create(:prepared_variant, prepared_product: fresh, variant_key: "x3", scale: "1:6", edition: "Exclusive")
        .sources.create!(role: "base", product_variant: create(:product_variant, product: fresh.supplier_product, variant_key: "x3", name: "Exclusive", scale: "1:6"))
      expect(says.call(%w[Regular Deluxe])).to include("Regular / 1:6, Deluxe / 1:6; only the new listing has Exclusive · 1:6; a pre-order")

      fresh.variants.where(variant_key: %w[x2 x3]).update_all(status: "withdrawn")
      expect(says.call(%w[Regular Deluxe])).to include("Regular / 1:6; no pair for Deluxe of the old listing; a pre-order")

      # One the old listing no longer has has no name there.
      candidate.update!(basis: candidate.basis.merge("unpaired" => { "product" => [ "gone" ], "listing" => [] }))
      get tab(old.supplier_product)
      expect(panel.at_css("dd").text.squish).to include("Regular / 1:6; no pair for 1 variant of the old listing; a pre-order")
    end

    # A second join: mira-b was left with the listing before the old one, which the old one never had.
    it "does not count one that stayed with a listing before the old one as the old listing's" do
      earlier = create(:product, :published, supplier: supplier, availability: "discontinued")
      row_of("mira-b").update!(variant_key: "former:#{earlier.id}:v")
      rule = lambda do
        candidate.update!(basis: Imports::Successors::Rule.predecessors(fresh.reload).sole.basis)
        get tab(old.supplier_product)
        panel.at_css("dd").text.squish
      end
      expect(candidate.reload.basis["unpaired"]["product"]).to eq(%w[old-0 old-1])
      expect(rule.call).to include("no pair for A of the old listing, and none for Regular · 1:6 and Deluxe · 1:6 of the new one; 1 variant stayed with an earlier listing; a pre-order")
      expect(form.css("[data-pair]").last.at_css("label").text.squish).to eq("mira-b at an earlier listing: B")
      expect(form.css("select").map { |select| select.css("option").last.text }).to eq([ "None of these: it stays with the old listing", "None of these: it stays with the earlier listing" ])
      row_of("mira-b").sources.destroy_all
      get tab(old.supplier_product)
      expect(form.css("[data-pair]").last.at_css("label").text.squish).to eq("mira-b at an earlier listing")

      candidate.update!(basis: candidate.basis.merge("unpaired" => { "product" => [ "former:#{earlier.id}:v" ], "listing" => [] }))
      get tab(old.supplier_product)
      expect(panel.at_css("dd").text.squish).to include("no variant pair; 1 variant stayed with an earlier listing; a pre-order")
    end

    it "asks for each variant of the shop which one it is, with what code found chosen beforehand" do
      get tab(old.supplier_product)

      expect(form.css("[data-pair]").map { |row| row.at_css("label").text.squish }).to eq([ "mira-a at the old listing: A", "mira-b at the old listing: B" ])
      expect(form.css("select").map { |select| [ select["name"], select["required"].present?, select.css("option").map { |option| [ option["value"], option.text ] } ] }).to eq(
        %w[mira-a mira-b].map do |sku|
          [ "pairs[#{row_of(sku).id}]", true, [ [ "", "Choose…" ], [ "x1", "Regular · 1:6" ], [ "x2", "Deluxe · 1:6" ], [ "stays", "None of these: it stays with the old listing" ] ] ]
        end
      )
      expect(form.css("option[selected]")).to be_empty

      old.supplier_product.variants.find_by!(variant_key: "old-1").update!(options: { "Version" => "Deluxe" })
      get tab(old.supplier_product)
      expect(form.css("option[selected]").map { |option| [ option.parent["name"], option["value"] ] }).to eq([ [ "pairs[#{row_of('mira-b').id}]", "x2" ] ])
    end

    it "joins as the person said, prepares nothing, and offers the undo" do
      join(row_of("mira-a").id => "x2", row_of("mira-b").id => "x1")

      expect(candidate.reload).to have_attributes(status: "joined", decided_by: admin.email)
      expect(%w[mira-a mira-b].map { |sku| row_of(sku).supplier_variant.variant_key }).to eq(%w[x2 x1])
      expect(queued).to eq([])
      get tab(candidate.product)
      expect(notice_text).to include("Joined. The product of the shop now follows the new listing. Its stock is still the shop's: take it over on the product's page.")
      expect(panel.css("form").map { |one| one.at_css("[name='_method']")&.[]("value") }).to eq([ "delete" ])

      delete undo_join_admin_product_preparation_path(candidate.product, candidate_id: candidate.id)
      expect(old.reload.supplier_product).to eq(candidate.former_product)
      expect(queued).to eq([ fresh.id ])
    end

    it "says that the stock follows only where it was taken over, before and after" do
      get tab(old.supplier_product)
      expect(form["data-turbo-confirm"]).to include("Its stock stays the shop's until you take it over.")

      old.shop_product.shop_variants.update_all(managed_since: 1.day.ago, managed_by: "owner@example.com", purchases_count_from: Date.current, location_id: "gid://shopify/Location/1")
      get tab(old.supplier_product)
      expect(form["data-turbo-confirm"]).to include("The stock of the shop's product follows the new listing from now on.")
      join(row_of("mira-a").id => "x2", row_of("mira-b").id => "x1")
      get tab(candidate.product)
      expect(notice_text).to include("Joined. The stock of the shop's product now follows the new listing.")
    end

    it "calls the product by the shop's title in the list, on the row of the new listing" do
      join(row_of("mira-a").id => "x2", row_of("mira-b").id => "x1")
      get admin_imports_path(hold: "joined")
      expect(page.css("tbody tr").sole.text.squish).to include("Joined into Made-up Saga - Mira | by Nimbus Studio")
    end

    describe "a wrong pair after the join" do
      def variant_named(sku) = old.shop_product.shop_variants.find_by!(sku: sku)
      def release(sku) = post(release_pair_admin_product_shop_path(candidate.product), params: { shop_variant: variant_named(sku).id })
      def pair(sku, key) = post(pair_again_admin_product_shop_path(candidate.product), params: { shop_variant: variant_named(sku).id, listed: key })
      def offered = page.css("#pair-again form").to_h { |one| [ one.at_css("label").text, one.css("option").filter_map { |option| option["value"].presence } ] }
      def paired = %w[mira-a mira-b].map { |sku| row_of(sku).reload.supplier_variant&.variant_key }

      def corrected
        %w[mira-a mira-b].each { |sku| release(sku) }
        get tab(candidate.product)
        expect(offered).to eq("mira-a" => %w[x1 x2], "mira-b" => %w[x1 x2])
        expect(page.at_css("#left-behind")).to be_nil
        pair("mira-a", "x2")
        pair("mira-b", "x1")
        get tab(candidate.product)
        expect([ paired, offered ]).to eq([ %w[x2 x1], {} ])
      end

      it "is released and made again by a person, and the join is undone after it" do
        before = old.variants.order(:id).map { |variant| [ variant.variant_key, variant.base_source.product_variant_id ] }
        join(row_of("mira-a").id => "x1", row_of("mira-b").id => "x2")
        corrected

        delete undo_join_admin_product_preparation_path(candidate.product, candidate_id: candidate.id)
        expect(old.reload.variants.order(:id).map { |variant| [ variant.variant_key, variant.base_source.product_variant_id ] }).to eq(before)
        expect(fresh.reload.variants.map { |variant| [ variant.status, variant.base_source.product_variant.product_id ] }).to all(eq([ "active", candidate.product_id ]))
      end

      it "is so after a join the import made by itself, too" do
        store_shop_values(editions: %w[Regular Deluxe])
        %w[Regular Deluxe].each_with_index { |word, index| old.supplier_product.variants.find_by!(variant_key: "old-#{index}").update!(options: { "Version" => word }) }
        candidate.update!(basis: Imports::Successors::Rule.predecessors(fresh.reload).sole.basis, reasons: [])
        Imports::Decisions.new(old.reload, by: Imports::Successors::AUTOMATIC).join_successor(candidate, carried_by: "same_title")
        expect(paired).to eq(%w[x1 x2])
        corrected

        delete undo_join_admin_product_preparation_path(candidate.product, candidate_id: candidate.id)
        expect([ candidate.reload.status, old.reload.supplier_product, paired ]).to eq([ "refused", candidate.former_product, %w[old-0 old-1] ])
      end

      it "offers one that stayed with the earlier listing too, and says what holds until then" do
        row_of("mira-b").sources.destroy_all
        join(row_of("mira-a").id => "x1", row_of("mira-b").id => "stays")
        get tab(candidate.product)

        expect(page.at_css("#left-behind").text.squish).to start_with("Stayed with the earlier listing when this product followed the new one: mira-b. While that listing is closed, the app offers your own units")
        expect(page.at_css("#pair-again").text).not_to include("its stock stays as it is")
        expect(page.at_css("#stock").text).not_to include("The supplier's listing is closed or gone.")
        expect(offered).to eq("mira-b" => %w[x2])
        pair("mira-b", "x2")
        expect(paired).to eq(%w[x1 x2])
      end

      # As the new listing's, which is open, its two units would stay on offer for good.
      it "gives one that had stayed back to the earlier listing once it is released: the next run takes its units off, and the undo is exact" do
        with_env(TakeInHelpers::SHOP_ENV) do
          @shop = WritableShop.new(self, products: [ in_shop(old, "mira-a" => 2, "mira-b" => 2) ])
          Shopify::ReferenceSync.call(client: shopify_client)
          read_waiting
          take_over(old)
          reading = ->(ids) { Product.where(id: ids).update_all(last_scraped_at: Time.current) && [] }
          stock = -> { maintain(old, reader: reading) && %w[mira-a mira-b].map { |sku| shop.stock_of(sku) } }
          before = old.reload.variants.order(:id).map { |variant| [ variant.variant_key, variant.base_source.product_variant_id ] }
          join(row_of("mira-a").id => "x1", row_of("mira-b").id => "stays")

          # Still paired with the earlier listing's variant: released, it follows that listing all the same.
          get tab(candidate.product)
          expect(page.at_css("#released-to-earlier").text.squish).to start_with("mira-b stayed with the earlier listing when this product followed the new one. Once released, it follows that listing")
          release("mira-b")
          pair("mira-b", "x2")
          expect(stock.call).to eq([ 2, 2 ])

          get tab(candidate.product)
          wrong = page.at_css("#release-pair")
          expect(wrong.at_css("p").text.squish).to eq("Release it, then choose the right variant of the listing. While the listing is open, the stock of mira-a stays as it is until then.")
          expect(wrong.at_css("#released-to-earlier").text.squish).to start_with("mira-b stayed with the earlier listing")
          expect(wrong.css("form").map { |one| one["data-turbo-confirm"] }).to match([ /no longer knows which variant/, /follows the earlier listing it stayed with/ ])
          release("mira-b")

          get tab(candidate.product)
          expect(page.at_css("#left-behind").text).to include("mira-b")
          expect(offered).to eq("mira-b" => %w[x2])
          expect(stock.call).to eq([ 2, 0 ])

          delete undo_join_admin_product_preparation_path(candidate.product, candidate_id: candidate.id)
          expect(old.reload.variants.order(:id).map { |variant| [ variant.variant_key, variant.base_source.product_variant_id ] }).to eq(before)
        end
      end

      it "says nothing of an earlier listing where no variant stayed with one" do
        join(row_of("mira-a").id => "x1", row_of("mira-b").id => "x2")
        get tab(candidate.product)
        expect(page.at_css("#release-pair p").text.squish).to eq("Release it, then choose the right variant of the listing. While the listing is open, the stock stays as it is until then.")
        expect(page.at_css("#released-to-earlier")).to be_nil
      end
    end

    it "changes nothing where a variant has no word, and says so" do
      [ { row_of("mira-a").id => "x2" }, "x2", {} ].each do |pairs|
        join(pairs)
        follow_redirect!
        expect(alert_text).to include("Say for each variant")
      end
      expect([ candidate.reload.status, old.reload.supplier_product ]).to eq([ "open", candidate.former_product ])
    end

    it "is counted and listed among those with a successor proposed, and the product stays out of the list otherwise" do
      get admin_imports_path
      expect(page.text.squish).to include("2 with a successor proposed")
      expect(page.css("tbody tr").map(&:text).join).not_to include(old.import_key)

      get admin_imports_path(successor: "proposed")
      expect(page.css("tbody tr").map { |row| row.at_css("td[data-cell='product'] .font-mono").text.strip }).to contain_exactly(old.import_key, fresh.import_key)
    end
  end

  it "refuses: the new listing is prepared as a product of its own" do
    post refuse_successor_admin_product_preparation_path(old.supplier_product, candidate_id: candidate.id)

    expect(candidate.reload).to have_attributes(status: "refused", decided_by: admin.email)
    expect(queued).to eq([ fresh.id ])
    follow_redirect!
    expect(notice_text).to include("Not joined")
  end

  it "takes only a proposal the page's product is a side of" do
    other = create(:product, :published, supplier: supplier)
    create(:prepared_product, supplier_product: other)

    post join_successor_admin_product_preparation_path(other, candidate_id: candidate.id)
    expect(response).to have_http_status(:not_found)
    delete undo_join_admin_product_preparation_path(other, candidate_id: candidate.id)
    expect(response).to have_http_status(:not_found)
    post refuse_successor_admin_product_preparation_path(other, candidate_id: candidate.id)
    expect(response).to have_http_status(:not_found)

    expect(candidate.reload.status).to eq("open")
  end

  describe "the list of prepared products" do
    it "counts and filters the products with a successor proposed" do
      bystander = create(:prepared_product, supplier_product: create(:product, :published, supplier: supplier), title: "Bystander")

      get admin_imports_path
      expect(page.text.squish).to include("2 with a successor proposed")

      get admin_imports_path(successor: "proposed")
      shown = page.css("tbody tr").map { |row| row.at_css("td[data-cell='product'] .font-mono").text.strip }
      expect(shown).to contain_exactly(old.import_key, fresh.import_key)
      expect(shown).not_to include(bystander.import_key)
    end

    it "leads from a joined product to the product it went into" do
      Imports::Decisions.new(old, by: admin.email).join_successor(candidate)
      old.update!(title: "Messmer | 1:6 Resin Statue | by Singularity Studio")

      get admin_imports_path(hold: "joined")

      row = page.css("tbody tr").sole
      expect(row.text.squish).to include("joined", "Joined into Messmer | 1:6 Resin Statue | by Singularity Studio")
      # The row's links (#77, PR 3: its name, its reason, its shop and its card's action) all lead to that product's page.
      expect(row.css("a").map { |link| link["href"].split("#").first }.uniq).to eq([ tab(candidate.product) ])
    end
  end
end
