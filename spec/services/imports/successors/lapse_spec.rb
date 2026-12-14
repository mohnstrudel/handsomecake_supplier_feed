require "rails_helper"

# When a successor proposal lapses (#71; owner, 2026-12-14: a pause or an
# exclusion of either listing ends a proposal; docs/IMPORT.md, "When a
# proposal lapses"). Built from rows; spec/services/imports/successor_spec.rb
# shows the lapse through the preparation, and
# spec/services/imports/successor_decisions_spec.rb through the decisions.
RSpec.describe Imports::Successors::Lapse do
  let(:supplier) { create(:fnc_supplier) }
  let(:automatic) { Imports::Successors::AUTOMATIC }
  let!(:old) { closed_preorder(supplier: supplier) }
  let!(:fresh) { new_listing(supplier: supplier) }
  let!(:candidate) { propose(old, fresh) }

  def propose(product, successor, **attributes)
    SuccessorCandidate.create!(prepared_product: product, successor: successor, product: successor.supplier_product, former_product: product.supplier_product, **attributes)
  end

  def reason = described_class.reason(candidate)

  describe ".reason" do
    it "is nil for a pair that stands" do
      expect(reason).to be_nil
    end

    it "names a hold of the product of the shop" do
      { "paused" => "product_paused", "excluded" => "product_excluded", "joined" => "another_joined" }.each do |hold, code|
        old.update!(hold: hold)
        expect(reason).to eq(code)
      end
    end

    it "names a product of the shop that lost its link" do
      ShopVariant.where(shop_product: old.shop_product).delete_all
      old.shop_product.delete

      expect(reason).to eq("product_unlinked")
    end

    it "names a product of the shop that reads another listing than the row names" do
      other = create(:product, :published, supplier: supplier)
      old.primary_source.update!(role: "alias")
      old.sources.create!(product: other, role: "primary", source_url: other.source_url)

      expect(reason).to eq("product_listing_changed")
    end

    it "does not lapse a row that names no former listing for the listing the product reads" do
      candidate.update!(former_product_id: nil)
      old.primary_source.update!(role: "alias")

      expect(reason).to be_nil
    end

    it "names a hold of the new listing's product" do
      { "paused" => "listing_paused", "excluded" => "listing_excluded", "joined" => "another_joined" }.each do |hold, code|
        fresh.update!(hold: hold)
        expect(reason).to eq(code)
      end
    end

    it "names a new listing that is in the shop, gone, or excluded by a step" do
      fresh.update!(exclusion_reasons: [ { "code" => "explicit_content", "detail" => "…", "step" => "image_review" } ])
      expect(reason).to eq("listing_ruled_out")

      fresh.supplier_product.update!(delisted_at: Time.current, availability: "discontinued")
      expect(reason).to eq("listing_gone")

      fresh.create_shop_product!(shopify_product_id: "gid://shopify/Product/1", origin: "existing", linked_by: "owner@example.com")
      expect(reason).to eq("listing_in_shop")
    end

    it "names the first cause in its order" do
      fresh.update!(hold: "paused")
      fresh.supplier_product.update!(delisted_at: Time.current)
      expect(reason).to eq("listing_paused")

      old.update!(hold: "excluded")
      expect(reason).to eq("product_excluded")
    end

    # #68: a product of the shop whose listing is gone is excluded by its
    # own step, and is what a successor is proposed for.
    it "lets the pair stand while the product of the shop is excluded by its own step" do
      old.update!(state: "excluded", eligibility: "excluded", exclusion_reasons: [ { "code" => "supplier_delisted", "detail" => "Gone.", "step" => "eligibility" } ])

      expect(reason).to be_nil
    end
  end

  describe ".call" do
    let(:decided) { { decided_by: "owner@example.com", decided_at: Time.current } }

    def lapse(rows = SuccessorCandidate.all, **options) = described_class.call(rows, by: automatic, cause: "spec", **options)

    it "lapses only open rows that no longer stand, and deletes none" do
      fresh.update!(hold: "paused")
      refused = propose(closed_preorder(supplier: supplier), fresh, status: "refused", **decided)
      joined = propose(closed_preorder(supplier: supplier), new_listing(supplier: supplier, hold: "joined"), status: "joined", carried_by: "person", **decided)
      standing = propose(closed_preorder(supplier: supplier, character: "Rellana"), new_listing(supplier: supplier, character: "Rellana"))
      untouched = [ refused, joined, standing ].map { |row| row.reload.attributes }

      expect { expect(lapse).to eq([ candidate ]) }.not_to change(SuccessorCandidate, :count)

      expect(candidate.reload).to have_attributes(status: "lapsed", lapse_reason: "listing_paused", lapsed_at: be_present, decided_by: nil)
      expect([ refused, joined, standing ].map { |row| row.reload.attributes }).to eq(untouched)
    end

    it "logs the lapse on both products, and nothing on a second call" do
      fresh.update!(hold: "excluded")

      lapse(run_key: "automation-3")
      expect(lapse).to eq([])

      shared = { "candidate" => candidate.id, "reason" => "listing_excluded", "cause" => "spec", "listing" => fresh.supplier_product.id,
                 "former_listing" => old.supplier_product.id, "run" => "automation-3" }
      expect(old.decisions.sole).to have_attributes(action: "lapse_successor", decided_by: automatic, details: shared.merge("successor" => fresh.id))
      expect(fresh.decisions.sole).to have_attributes(action: "lapse_successor", decided_by: automatic, details: shared.merge("product" => old.id))
    end

    it "logs the codes of the exclusion that ruled the new listing out" do
      fresh.update!(exclusion_reasons: [ { "code" => "action_figure", "detail" => "…", "step" => "analysis" } ])

      lapse

      expect(fresh.decisions.sole.details).to include("reason" => "listing_ruled_out", "exclusions" => [ "action_figure" ])
    end

    it "takes the caller's reason, else the row's own, else the fallback, and leaves a row without any open" do
      expect(lapse).to eq([])
      expect(candidate.reload.status).to eq("open")

      lapse(fallback: "no_longer_candidate")
      expect(candidate.reload.lapse_reason).to eq("no_longer_candidate")

      other = propose(closed_preorder(supplier: supplier), fresh)
      fresh.update!(hold: "paused")
      lapse(reason: "another_joined", fallback: "no_longer_candidate")
      expect(other.reload.lapse_reason).to eq("another_joined")
    end

    it "makes the step successor of the new side due again, and no other step or product" do
      steps = [ fresh, old ].flat_map { |prepared| %w[successor analysis].map { |name| prepared.steps.create!(name: name, status: "succeeded", input_fingerprint: "#{name}-#{prepared.id}") } }
      fresh.update!(hold: "paused")

      lapse

      expect(steps.map { |step| [ step.prepared_product_id, step.name, step.reload.input_fingerprint ] }).to eq(
        [ [ fresh.id, "successor", nil ], [ fresh.id, "analysis", "analysis-#{fresh.id}" ], [ old.id, "successor", "successor-#{old.id}" ], [ old.id, "analysis", "analysis-#{old.id}" ] ]
      )
    end

    it "resets nothing without rearm" do
      step = fresh.steps.create!(name: "successor", status: "succeeded", input_fingerprint: "abc")

      lapse(fallback: "no_longer_candidate", rearm: false)

      expect([ candidate.reload.status, step.reload.input_fingerprint ]).to eq(%w[lapsed abc])
    end
  end

  describe ".sweep" do
    it "lapses what no longer stands, leaves what stands, and leaves a row whose product is being worked on" do
      fresh.update!(hold: "paused")
      standing = propose(closed_preorder(supplier: supplier, character: "Rellana"), new_listing(supplier: supplier, character: "Rellana"))
      busy_old = closed_preorder(supplier: supplier, character: "Malenia")
      busy = propose(busy_old, new_listing(supplier: supplier, character: "Malenia", hold: "excluded"))
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      other = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
      other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{busy_old.id})")
      step = fresh.steps.create!(name: "successor", status: "succeeded", input_fingerprint: "abc")

      result = described_class.sweep(by: automatic)

      expect(result.lapsed).to eq([ candidate ])
      expect([ result.standing, result.busy ]).to eq([ 1, 1 ])
      expect([ candidate.reload.lapse_reason, standing.reload.status, busy.reload.status ]).to eq(%w[listing_paused open open])
      expect(old.decisions.sole.details).to include("cause" => "sweep")
      expect(step.reload.input_fingerprint).to be_nil
    ensure
      other&.close
    end
  end

  describe "the database" do
    it "refuses a reason on a row that is not lapsed, a reason without its time, and an unknown reason" do
      [
        "UPDATE successor_candidates SET lapse_reason = 'listing_paused', lapsed_at = now() WHERE id = #{candidate.id}",
        "UPDATE successor_candidates SET status = 'lapsed', lapse_reason = 'listing_paused' WHERE id = #{candidate.id}",
        "UPDATE successor_candidates SET status = 'lapsed', lapse_reason = 'tired', lapsed_at = now() WHERE id = #{candidate.id}"
      ].each do |statement|
        expect { SuccessorCandidate.transaction(requires_new: true) { SuccessorCandidate.connection.execute(statement) } }.to raise_error(ActiveRecord::StatementInvalid, /check constraint/)
      end
      expect(candidate.reload).to have_attributes(status: "open", lapse_reason: nil)
    end

    it "allows a lapsed row without a reason, as rows lapsed before #71 are" do
      candidate.update!(status: "lapsed")

      expect(candidate.reload).to have_attributes(status: "lapsed", lapse_reason: nil, lapsed_at: nil)
    end
  end
end
