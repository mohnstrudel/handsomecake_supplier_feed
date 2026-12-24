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

  def page = Nokogiri::HTML(response.body)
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
