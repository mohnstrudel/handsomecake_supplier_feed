require "rails_helper"

RSpec.describe Imports::Successors::Evidence do
  let(:supplier) { create(:fnc_supplier) }

  def evidence(old, fresh) = described_class.call(old.reload, fresh.reload)
  def pair(old, fresh, file, other = file) = [ old.images.detect { |image| image.sha256 == photo_sha(file) }.id, fresh.images.detect { |image| image.sha256 == photo_sha(other) }.id ]

  describe "identical files" do
    it "carry a join from two on" do
      old = closed_preorder(supplier: supplier, files: %w[front back side])
      fresh = new_listing(supplier: supplier, files: %w[front back other])

      result = evidence(old, fresh)

      expect(result).to have_attributes(identical_count: 2, similar_count: 0, carries: "identical_photos")
      expect(result.to_h).to include(
        "version" => "1", "photos" => { "old" => 3, "new" => 3 }, "fingerprinted" => { "old" => 3, "new" => 3 },
        "identical" => [ pair(old, fresh, "front"), pair(old, fresh, "back") ], "similar" => [], "shared" => 0, "carries" => "identical_photos"
      )
    end

    it "do not carry with one" do
      old = closed_preorder(supplier: supplier, files: %w[front back])
      fresh = new_listing(supplier: supplier, files: %w[front other])

      expect(evidence(old, fresh)).to have_attributes(identical_count: 1, carries: nil)
    end

    it "count once each, whatever a gallery repeats" do
      old = closed_preorder(supplier: supplier, files: %w[front front])
      fresh = new_listing(supplier: supplier, files: %w[front front])

      expect(evidence(old, fresh)).to have_attributes(identical_count: 1, carries: nil)
    end

    it "are not found where a side has a single approved photo" do
      old = closed_preorder(supplier: supplier, files: %w[front])
      fresh = new_listing(supplier: supplier, files: %w[front back])

      expect(evidence(old, fresh)).to have_attributes(identical_count: 1, carries: nil)
    end

    it "never count a photo that is not approved" do
      old = closed_preorder(supplier: supplier, files: %w[front back])
      fresh = new_listing(supplier: supplier, files: %w[front back])
      fresh.images.last.update!(status: "manual_review", reviewed_status: "manual_review")
      old.images.first.update!(status: "excluded", reviewed_status: "excluded", reasons: [ "exposed_genitals" ])

      expect(evidence(old, fresh)).to have_attributes(identical_count: 0, carries: nil)
      expect(evidence(old, fresh).to_h["photos"]).to eq("old" => 1, "new" => 1)
    end

    it "leave out a file another prepared product has, whatever its status, or a third listing's image" do
      old = closed_preorder(supplier: supplier, files: %w[banner chart front back])
      fresh = new_listing(supplier: supplier, files: %w[banner chart front back])
      third = new_listing(supplier: supplier, character: "Malenia", files: %w[banner])
      third.images.sole.update!(status: "excluded", reviewed_status: "excluded", reasons: [ "other" ])
      create(:product_image, product: create(:product, :published, supplier: supplier), sha256: photo_sha("chart"))

      result = evidence(old, fresh)

      expect(result.to_h).to include("identical" => [ pair(old, fresh, "front"), pair(old, fresh, "back") ], "shared" => 2, "carries" => "identical_photos")
    end

    it "take a product joined into one of the two for no third" do
      old = closed_preorder(supplier: supplier, files: %w[front back])
      fresh = new_listing(supplier: supplier, files: %w[front back])
      earlier = new_listing(supplier: supplier, files: %w[front back], hold: "joined")
      SuccessorCandidate.create!(prepared_product: old, successor: earlier, status: "joined", carried_by: "person", decided_by: "owner@example.com", decided_at: Time.current)
      old.sources.create!(product: earlier.supplier_product, role: "alias", source_url: earlier.supplier_product.source_url)

      expect(evidence(old, fresh)).to have_attributes(identical_count: 2, carries: "identical_photos")
    end
  end

  describe "similar photos" do
    it "carry a join from three" do
      old = closed_preorder(supplier: supplier, files: %w[front back side top])
      fresh = new_listing(supplier: supplier, files: %w[front-2 back-2 side-2], prints: { "front-2" => saved_again("front"), "back-2" => saved_again("back"), "side-2" => saved_again("side") })

      result = evidence(old, fresh)

      expect(result).to have_attributes(identical_count: 0, similar_count: 3, carries: "similar_photos")
      expect(result.to_h["similar"]).to eq([ [ *pair(old, fresh, "front", "front-2"), 2 ], [ *pair(old, fresh, "back", "back-2"), 2 ], [ *pair(old, fresh, "side", "side-2"), 2 ] ])
    end

    it "do not carry with two" do
      old = closed_preorder(supplier: supplier, files: %w[front back side top])
      fresh = new_listing(supplier: supplier, files: %w[front-2 back-2], prints: { "front-2" => saved_again("front"), "back-2" => saved_again("back") })

      expect(evidence(old, fresh)).to have_attributes(similar_count: 2, carries: nil)
    end

    it "carry a join with an identical file, one and two" do
      old = closed_preorder(supplier: supplier, files: %w[front back side top])
      fresh = new_listing(supplier: supplier, files: %w[front back-2 side-2], prints: { "back-2" => saved_again("back"), "side-2" => saved_again("side", bits: 4) })

      expect(evidence(old, fresh)).to have_attributes(identical_count: 1, similar_count: 2, carries: "similar_photos")
    end

    it "count a photo that is not alike enough as none" do
      old = closed_preorder(supplier: supplier, files: %w[front back side])
      fresh = new_listing(supplier: supplier, files: %w[a b c], prints: { "a" => saved_again("front", bits: 5), "b" => saved_again("back"), "c" => saved_again("side") })

      expect(evidence(old, fresh)).to have_attributes(similar_count: 2, carries: nil)
    end

    it "pair one to one, the smallest distance first" do
      old = closed_preorder(supplier: supplier, files: %w[front])
      fresh = new_listing(supplier: supplier, files: %w[far near], prints: { "far" => saved_again("front", bits: 3), "near" => saved_again("front", bits: 1) })

      expect(evidence(old, fresh).to_h["similar"]).to eq([ [ *pair(old, fresh, "front", "near"), 1 ] ])
    end

    it "leave out a pair a photo of another prepared product is alike to" do
      old = closed_preorder(supplier: supplier, files: %w[front back side])
      prints = { "front-2" => saved_again("front"), "back-2" => saved_again("back"), "side-2" => saved_again("side") }
      fresh = new_listing(supplier: supplier, files: %w[front-2 back-2 side-2], prints: prints)
      new_listing(supplier: supplier, character: "Malenia", files: %w[side-3], prints: { "side-3" => saved_again("side", bits: 3) })

      result = evidence(old, fresh)

      expect(result).to have_attributes(similar_count: 2, carries: nil)
      expect(result.to_h["shared_similar"]).to eq(1)
    end

    it "give nothing where a side has no fingerprint" do
      old = closed_preorder(supplier: supplier, files: %w[front back side], prints: { "front" => nil, "back" => nil, "side" => nil })
      fresh = new_listing(supplier: supplier, files: %w[front-2 back-2 side-2], prints: { "front-2" => saved_again("front"), "back-2" => saved_again("back"), "side-2" => saved_again("side") })

      result = evidence(old, fresh)

      expect(result).to have_attributes(similar_count: 0, carries: nil)
      expect(result.to_h["fingerprinted"]).to eq("old" => 0, "new" => 3)
    end

    it "never pair photos that are the same file, a shared one least of all" do
      old = closed_preorder(supplier: supplier, files: %w[banner back side])
      fresh = new_listing(supplier: supplier, files: %w[banner back-2 side-2], prints: { "back-2" => saved_again("back"), "side-2" => saved_again("side") })
      new_listing(supplier: supplier, character: "Malenia", files: %w[banner], prints: { "banner" => nil })

      expect(evidence(old, fresh)).to have_attributes(identical_count: 0, similar_count: 2, carries: nil)
    end
  end
end
