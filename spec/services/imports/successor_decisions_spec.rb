require "rails_helper"

# Joining a new listing into its product of the shop, refusing it, and
# undoing a join (Imports::Decisions; docs/IMPORT.md, "A successor listing").
# The products are built from rows; spec/services/imports/successor_spec.rb
# shows the same with the preparation.
RSpec.describe "Successor decisions" do
  let(:supplier) { create(:fnc_supplier) }
  let(:admin) { "owner@example.com" }
  let(:deluxe) { { key: "2045", scale: "1:6", edition: "Deluxe" } }
  let!(:old) { closed_preorder(supplier: supplier, variants: [ SuccessorHelpers::VARIANT.merge(sku: "messmer-regular"), deluxe.merge(sku: "messmer-deluxe") ]) }
  let!(:fresh) do
    new_listing(supplier: supplier, variants: [ { key: "default", scale: "1:6", edition: "Regular", sku: "messmer-regular-2" }, { key: "9002", scale: "1:6", edition: "Deluxe" } ])
  end
  let!(:candidate) { SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product) }

  def decisions(prepared = old, by: admin) = Imports::Decisions.new(prepared, by: by)
  def variant(prepared, key) = prepared.variants.reload.detect { |row| row.variant_key == key }

  # What a join changes and an undo puts back.
  def snapshot(*products)
    products.map do |product|
      product.reload
      {
        hold: [ product.hold, product.hold_note ],
        sources: product.sources.order(:role, :id).map { |source| [ source.product_id, source.role, source.source_url ] },
        variants: product.variants.order(:id).map { |row| [ row.id, row.variant_key, row.status, row.status_reasons, row.base_source&.product_variant_id ] }
      }
    end
  end

  describe "a person's join" do
    it "makes the new listing the product's, moves the variants and holds the new product" do
      old_regular, old_deluxe = old.variants.to_a
      new_regular, new_deluxe = fresh.variants.to_a
      old_listing = old.supplier_product
      new_listing = fresh.supplier_product
      shop_variants = ShopVariant.order(:id).map(&:attributes)

      decisions.join_successor(candidate)

      old.reload
      expect(old.supplier_product).to eq(new_listing)
      expect(old.sources.map { |source| [ source.product_id, source.role ] }).to contain_exactly([ old_listing.id, "alias" ], [ new_listing.id, "primary" ])
      expect(old.variants.reload.map { |row| [ row.id, row.variant_key, row.sources.map { |source| [ source.product_variant_id, source.role ] } ] }).to eq(
        [ [ old_regular.id, "default", [ [ new_regular.base_source.product_variant_id, "base" ] ] ],
          [ old_deluxe.id, "9002", [ [ new_deluxe.base_source.product_variant_id, "base" ] ] ] ]
      )
      expect(ShopVariant.order(:id).map(&:attributes)).to eq(shop_variants)
      expect(fresh.reload).to have_attributes(hold: "joined", state: "excluded", eligibility: "excluded")
      expect(fresh.hold_note).to include("prepared product #{old.id}")
      expect(fresh.exclusion_reasons).to eq([ { "code" => "joined", "detail" => fresh.hold_note } ])
      expect(codes(fresh.review_reasons)).not_to include("supplier_listing_gone")
      expect(fresh.sources).to be_empty
      expect(fresh.variants.map { |row| [ row.status, row.status_reasons, row.sku ] }).to eq([ [ "withdrawn", [ "joined" ], nil ], [ "withdrawn", [ "joined" ], nil ] ])
      expect(candidate.reload).to have_attributes(status: "joined", carried_by: "person", decided_by: admin, decided_at: be_present)
      expect(Imports::Intake.linked(new_listing)).to eq(old)
    end

    it "writes one log entry on each product with what an undo needs" do
      new_listing = fresh.supplier_product
      decisions.join_successor(candidate)

      mine = old.decisions.sole
      theirs = fresh.decisions.sole
      expect([ mine.action, theirs.action, mine.decided_by, theirs.decided_by ]).to eq([ "join_successor", "join_successor", admin, admin ])
      expect(mine.details).to include(
        "candidate" => candidate.id, "successor" => fresh.id, "listing" => new_listing.id, "automatic" => false, "carried_by" => "person",
        "variants" => contain_exactly(include("key" => "default", "new_key" => "default"), include("key" => "2045", "new_key" => "9002")),
        "successor_state" => include("hold" => nil, "variants" => include(include("sku" => "messmer-regular-2")))
      )
      expect(theirs.details).to include("candidate" => candidate.id, "product" => old.id, "carried_by" => "person")
    end

    it "gives a variant without a pair a key no listing has, in two passes, and keeps the SKU a person set" do
      fresh.variants.last.update!(status: "excluded")
      kept = variant(fresh, "default")
      kept.correct(sku: "kept-by-a-person")
      kept.save!
      # The new listing names its other variant as the product's unpaired one did.
      variant(fresh, "9002").update_columns(variant_key: "2045")

      decisions.join_successor(candidate)

      expect(old.variants.reload.map(&:variant_key)).to eq([ "default", "former:#{old.sources.find_by(role: 'alias').product_id}:2045" ])
      expect(fresh.variants.reload.map(&:sku)).to eq([ "kept-by-a-person", nil ])
    end

    it "lapses the other open proposals of both products" do
      other_old = closed_preorder(supplier: supplier)
      other_new = new_listing(supplier: supplier)
      lapsing = [
        SuccessorCandidate.create!(prepared_product: other_old, successor: fresh), SuccessorCandidate.create!(prepared_product: old, successor: other_new)
      ]
      unrelated = SuccessorCandidate.create!(prepared_product: other_old, successor: other_new)

      decisions.join_successor(candidate)

      expect(lapsing.map { |row| row.reload.status }).to eq(%w[lapsed lapsed])
      expect(unrelated.reload.status).to eq("open")
    end

    it "is refused where it cannot be right, and changes nothing" do
      before = snapshot(old, fresh)
      checks = {
        -> { old.update!(hold: "paused") } => /on hold/,
        -> { fresh.create_shop_product!(shopify_product_id: "gid://shopify/Product/5", origin: "existing", linked_by: admin) } => /in the shop as a product already/,
        -> { fresh.other_statues.create!(shopify_product_id: old.shop_product.shopify_product_id, basis: "title", decided_by: admin) } => /two are different statues/,
        -> { fresh.variants.each { |row| row.update!(edition: "Exclusive") } } => /variants of the two listings do not match/,
        -> { candidate.update!(status: "refused", decided_by: admin, decided_at: Time.current) } => /decided already \(refused\)/
      }

      checks.each do |change, message|
        ActiveRecord::Base.transaction do
          change.call
          expect { decisions.join_successor(candidate.reload) }.to raise_error(Imports::Error, message)
          raise ActiveRecord::Rollback
        end
      end

      expect(snapshot(old, fresh)).to eq(before)
      expect(ImportDecision.count).to eq(0)
    end

    it "is a person's: a person's join rests on their decision" do
      expect { decisions.join_successor(candidate, carried_by: "model") }.to raise_error(Imports::Error, /rests on their decision/)
    end

    it "is not prevented by a person's pause of the new product" do
      fresh.update!(hold: "paused")

      decisions.join_successor(candidate)

      expect(fresh.reload.hold).to eq("joined")
      expect(old.decisions.sole.details.dig("successor_state", "hold")).to eq("paused")
    end
  end

  describe "a join the import makes by itself" do
    let(:automatic) { Imports::Successors::AUTOMATIC }

    it "rests on evidence that still carries it" do
      decisions(by: automatic).join_successor(candidate, carried_by: "identical_photos", run_key: "automation-7")

      expect(candidate.reload).to have_attributes(status: "joined", carried_by: "identical_photos", decided_by: automatic)
      expect(old.decisions.sole.details).to include("automatic" => true, "run" => "automation-7", "carried_by" => "identical_photos")
    end

    it "is refused when the evidence or the rule no longer carry it" do
      expect { decisions(by: automatic).join_successor(candidate, carried_by: "model") }.to raise_error(Imports::Error, /no longer carry/)
      expect { decisions(by: automatic).join_successor(candidate, carried_by: "person") }.to raise_error(Imports::Error, /rests on the photos/)

      fresh.images.each { |image| image.update!(sha256: format("%064x", image.id), visual_hash: nil) }
      expect { decisions(by: automatic).join_successor(candidate, carried_by: "identical_photos") }.to raise_error(Imports::Error, /no longer carry/)

      expect(candidate.reload.status).to eq("open")
      expect(fresh.reload.hold).to be_nil
    end

    # #68: the title, the first evidence.
    it "rests on the same title where the titles still carry it, and is refused where they no longer do" do
      fresh.supplier_product.update!(original_title: "【IN STOCK】Messmer Singularity with LED")
      fresh.images.each { |image| image.update!(sha256: format("%064x", image.id), visual_hash: nil) }
      expect { decisions(by: automatic).join_successor(candidate, carried_by: "identical_photos") }.to raise_error(Imports::Error, /no longer carry/)

      fresh.supplier_product.update!(original_title: "【IN STOCK】Messmer Singularity Deluxe with LED")
      expect { decisions(by: automatic).join_successor(candidate, carried_by: "same_title") }.to raise_error(Imports::Error, /no longer carry.*title_differs/)

      fresh.supplier_product.update!(original_title: "【IN STOCK】Messmer Singularity with LED")
      decisions(by: automatic).join_successor(candidate, carried_by: "same_title")

      expect(candidate.reload).to have_attributes(status: "joined", carried_by: "same_title", decided_by: automatic)
      expect(old.decisions.sole.details).to include("automatic" => true, "carried_by" => "same_title")
    end

    it "is refused for a listing that was no pre-order on the same title without an agreeing photo" do
      old.supplier_product.update!(original_title: "【IN STOCK】Singularity Studio Messmer with LED")
      fresh.supplier_product.update!(original_title: "【IN STOCK】Messmer Singularity with LED")
      photos = fresh.images.map { |image| [ image, image.sha256, image.visual_hash ] }
      fresh.images.each { |image| image.update!(sha256: format("%064x", image.id), visual_hash: nil) }

      expect { decisions(by: automatic).join_successor(candidate, carried_by: "same_title") }.to raise_error(Imports::Error, /title_and_photo_needed/)

      image, sha256, print = photos.first
      image.update!(sha256: sha256, visual_hash: print)
      decisions(by: automatic).join_successor(candidate, carried_by: "same_title")
      expect(candidate.reload).to have_attributes(status: "joined", carried_by: "same_title")
    end

    it "is refused while a second product of the shop is a candidate" do
      closed_preorder(supplier: supplier)

      expect { decisions(by: automatic).join_successor(candidate, carried_by: "identical_photos") }.to raise_error(Imports::Error, /several_candidates/)
    end
  end

  describe "a refusal" do
    it "keeps the pair from being proposed again" do
      decisions.refuse_successor(candidate)

      expect(candidate.reload).to have_attributes(status: "refused", decided_by: admin, carried_by: nil)
      expect([ old.decisions.sole.action, fresh.decisions.sole.action ]).to eq(%w[refuse_successor refuse_successor])
      expect(Imports::Successors::Rule.predecessors(fresh.reload)).to be_empty
      expect(fresh.reload.hold).to be_nil
    end

    it "is made on the product of the shop" do
      expect { decisions(fresh).refuse_successor(candidate) }.to raise_error(ArgumentError)
    end
  end

  describe "an undo" do
    it "puts back what the join changed, refuses the pair and leaves the ledger alone" do
      shop_variant = old.variants.first.shop_variant
      shop_variant.stock_entries.create!(reason: "starting_stock", quantity_before: 0, quantity_after: 2, change: 2, location_id: "gid://shopify/Location/1",
                                         recorded_by: admin, created_at: 1.day.ago)
      before = snapshot(old, fresh)
      ledger = StockEntry.order(:id).map(&:attributes)
      fresh.steps.create!(name: "identity", status: "succeeded", input_fingerprint: "abc")
      decisions.join_successor(candidate)

      decisions.undo_join(candidate)

      expect(snapshot(old, fresh)).to eq(before)
      expect(candidate.reload).to have_attributes(status: "refused", carried_by: nil, decided_by: admin)
      expect(StockEntry.order(:id).map(&:attributes)).to eq(ledger)
      expect(fresh.steps.find_by(name: "identity").input_fingerprint).to be_nil
      expect(old.decisions.order(:id).map(&:action)).to eq(%w[join_successor undo_join])
      expect(fresh.decisions.order(:id).map(&:action)).to eq(%w[join_successor undo_join])
      expect(Imports::Successors::Rule.predecessors(fresh.reload)).to be_empty
    end

    it "gives a variant created since a key no listing has and withdraws it" do
      decisions.join_successor(candidate)
      added = create(:prepared_variant, prepared_product: old, variant_key: "2045")

      decisions.undo_join(candidate)

      expect(added.reload).to have_attributes(variant_key: "former:#{fresh.supplier_product.id}:2045", status: "withdrawn")
      expect(variant(old, "2045")).to be_present
    end

    it "is a person's only, and needs the product to read the listing it was joined with" do
      decisions.join_successor(candidate)

      expect { decisions(by: Imports::Successors::AUTOMATIC).undo_join(candidate) }.to raise_error(Imports::Error, /Only a person/)
      old.primary_source.update!(role: "alias")
      old.sources.find_by(product_id: candidate.former_product_id).update!(role: "primary")
      expect { decisions.undo_join(candidate) }.to raise_error(Imports::Error, /follows another listing by now/)
    end

    it "refuses to put back a variant of the former listing that is gone" do
      decisions.join_successor(candidate)
      gone = old.decisions.sole.details["variants"].first["product_variant"]
      ProductVariant.find(gone).destroy!

      expect { decisions.undo_join(candidate) }.to raise_error(Imports::Error, /cannot be undone exactly/)
      expect(candidate.reload.status).to eq("joined")
    end

    it "is refused for a proposal that was not joined" do
      expect { decisions.undo_join(candidate) }.to raise_error(Imports::Error, /nothing to undo/)
    end
  end

  # #71 (owner, 2026-12-14): a pause or an exclusion of either listing ends a
  # proposal; only the step opens it again.
  describe "a lapse" do
    def lapse_entries(prepared) = prepared.decisions.where(action: "lapse_successor").map(&:details)

    def other_connection
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    end

    {
      "listing_paused" => [ :fresh, :pause, "pause" ], "listing_excluded" => [ :fresh, :exclude, "exclude" ],
      "product_paused" => [ :old, :pause, "pause" ], "product_excluded" => [ :old, :exclude, "exclude" ]
    }.each do |code, (side, action, logged)|
      it "follows a person's #{action} of the #{side == :fresh ? 'new listing' : 'product of the shop'} (#{code}), logged on both products" do
        prepared = public_send(side)

        expect { decisions(prepared).public_send(action, "Look at it next week.") }.not_to change(SuccessorCandidate, :count)

        expect(candidate.reload).to have_attributes(status: "lapsed", lapse_reason: code, lapsed_at: be_present, decided_by: nil)
        expect(prepared.reload.hold).to eq(action == :pause ? "paused" : "excluded")
        own = prepared.decisions.find_by(action: logged)
        expect(own).to have_attributes(decided_by: admin, details: { "note" => "Look at it next week.", "lapsed" => [ candidate.id ] })
        shared = { "candidate" => candidate.id, "reason" => code, "cause" => logged, "listing" => fresh.supplier_product.id, "former_listing" => old.supplier_product.id }
        expect(lapse_entries(old)).to eq([ shared.merge("successor" => fresh.id) ])
        expect(lapse_entries(fresh)).to eq([ shared.merge("product" => old.id) ])
        expect(ImportDecision.where(action: "lapse_successor").pluck(:decided_by)).to eq([ admin, admin ])
      end
    end

    it "follows a link of the new listing to a product of the shop (listing_in_shop)" do
      decisions(fresh).link_shop_product("12345", basis: "manual")

      expect(candidate.reload).to have_attributes(status: "lapsed", lapse_reason: "listing_in_shop")
      expect(fresh.decisions.find_by(action: "link_shop_product").details).to include("lapsed" => [ candidate.id ])
      expect(lapse_entries(old).sole).to include("reason" => "listing_in_shop", "cause" => "link_shop_product")
    end

    it "follows the unlink of the product of the shop (product_unlinked)" do
      old.shop_product.shop_variants.each(&:destroy!)
      old.shop_product.update!(origin: "existing", basis: "manual")
      step = fresh.steps.create!(name: "successor", status: "succeeded", input_fingerprint: "abc")

      decisions(old).unlink_shop_product

      expect(candidate.reload).to have_attributes(status: "lapsed", lapse_reason: "product_unlinked")
      expect(lapse_entries(fresh).sole).to include("reason" => "product_unlinked", "cause" => "unlink_shop_product")
      expect(step.reload.input_fingerprint).to be_nil
    end

    it "follows an undo for a proposal opened since the join, which names the listing the product no longer reads (product_listing_changed)" do
      decisions.join_successor(candidate)
      later = new_listing(supplier: supplier)
      since = SuccessorCandidate.create!(prepared_product: old, successor: later, product: later.supplier_product, former_product: old.reload.supplier_product)

      decisions.undo_join(candidate)

      expect(candidate.reload.status).to eq("refused")
      expect(since.reload).to have_attributes(status: "lapsed", lapse_reason: "product_listing_changed")
      expect(old.decisions.where(action: "undo_join").sole.details).to include("lapsed" => [ since.id ])
      expect(fresh.decisions.where(action: "undo_join").sole.details).to include("lapsed" => [ since.id ])
      expect(lapse_entries(later).sole).to include("reason" => "product_listing_changed", "cause" => "undo_join", "product" => old.id)
    end

    it "follows a join of another proposal of either product (another_joined), logged on both products of each row" do
      other_old = closed_preorder(supplier: supplier)
      other_new = new_listing(supplier: supplier)
      lapsing = [ SuccessorCandidate.create!(prepared_product: other_old, successor: fresh), SuccessorCandidate.create!(prepared_product: old, successor: other_new) ]
      step = other_new.steps.create!(name: "successor", status: "succeeded", input_fingerprint: "abc")

      decisions.join_successor(candidate)

      expect(lapsing.map { |row| row.reload.lapse_reason }).to eq(%w[another_joined another_joined])
      # The other new listing's stop would otherwise stay with nobody to end it.
      expect(step.reload.input_fingerprint).to be_nil
      expect(lapse_entries(other_old).sole).to include("candidate" => lapsing.first.id, "reason" => "another_joined", "cause" => "join_successor")
      expect(lapse_entries(other_new).sole).to include("candidate" => lapsing.last.id, "reason" => "another_joined")
      expect(lapse_entries(old).map { |entry| entry["candidate"] }).to eq([ lapsing.last.id ])
      expect(lapse_entries(fresh).map { |entry| entry["candidate"] }).to eq([ lapsing.first.id ])
    end

    it "leaves the proposals of other products open" do
      other = SuccessorCandidate.create!(prepared_product: closed_preorder(supplier: supplier, character: "Rellana"), successor: new_listing(supplier: supplier, character: "Rellana"))

      decisions(fresh).pause

      expect([ candidate.reload.status, other.reload.status ]).to eq(%w[lapsed open])
    end

    it "is not undone by a release: it opens nothing, and leaves the new listing's step successor due" do
      step = fresh.steps.create!(name: "successor", status: "succeeded", input_fingerprint: "abc",
                                 result: { "stop" => [ { "code" => "successor_undecided", "detail" => "…" } ] })
      decisions(fresh).pause

      decisions(fresh).release

      expect(fresh.reload.hold).to be_nil
      expect(candidate.reload).to have_attributes(status: "lapsed", lapse_reason: "listing_paused")
      expect(step.reload.input_fingerprint).to be_nil
      expect(fresh.decisions.find_by(action: "release").details).to eq({ "was" => "paused" })
      expect(ImportDecision.where(action: "reopen_successor")).to be_empty
    end

    it "makes the new listing's step due after the release of the product of the shop" do
      step = fresh.steps.create!(name: "successor", status: "succeeded", input_fingerprint: "abc")
      decisions(old).pause
      decisions(old).release

      expect([ candidate.reload.status, step.reload.input_fingerprint ]).to eq([ "lapsed", nil ])
    end

    it "changes nothing while the other product of a proposal is being worked on" do
      other = other_connection
      [ [ old, fresh, "The other product" ], [ fresh, old, "The other product" ], [ fresh, fresh, "The product is" ] ].each do |locked, decided_on, message|
        other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{locked.id})")
        expect { decisions(decided_on).pause }.to raise_error(Imports::Busy, /\A#{message}/)
        other.exec("SELECT pg_advisory_unlock(#{Imports::Lock::NAMESPACE}, #{locked.id})")
      end

      expect([ old.reload.hold, fresh.reload.hold ]).to eq([ nil, nil ])
      expect(candidate.reload).to have_attributes(status: "open", lapse_reason: nil)
      expect(ImportDecision.count).to eq(0)
    ensure
      other&.close
    end

    it "changes nothing where a proposal was opened after the other products were locked" do
      allow_any_instance_of(Imports::Decisions).to receive(:partners).and_return([])

      expect { decisions(fresh).pause }.to raise_error(Imports::Busy, /The other product/)

      expect([ fresh.reload.hold, candidate.reload.status, ImportDecision.count ]).to eq([ nil, "open", 0 ])
    end

    it "takes no lock but the product's own without an open proposal" do
      decisions.refuse_successor(candidate)
      other = other_connection
      other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{old.id})")

      decisions(fresh).pause

      expect(fresh.reload.hold).to eq("paused")
      expect(fresh.decisions.find_by(action: "pause").details).to eq({})
    ensure
      other&.close
    end
  end

  it "leaves a joined product to the undo: no release, pause or exclusion" do
    decisions.join_successor(candidate)

    %i[release pause exclude].each do |action|
      expect { decisions(fresh).public_send(action) }.to raise_error(Imports::Error, /press "Undo" on the page of that product/)
    end
    expect(fresh.reload.hold).to eq("joined")
  end

  it "changes nothing while either product is being worked on" do
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    other = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
    before = snapshot(old, fresh)

    [ old, fresh ].each do |locked|
      other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{locked.id})")
      expect { decisions.join_successor(candidate) }.to raise_error(Imports::Busy)
      expect { decisions.refuse_successor(candidate) }.to raise_error(Imports::Busy)
      other.exec("SELECT pg_advisory_unlock(#{Imports::Lock::NAMESPACE}, #{locked.id})")
    end

    expect(snapshot(old, fresh)).to eq(before)
    expect([ candidate.reload.status, ImportDecision.count ]).to eq([ "open", 0 ])
  ensure
    other&.close
  end
end
