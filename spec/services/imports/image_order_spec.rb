require "rails_helper"

# The rule that chooses the first and the second image of a new product in
# the shop from what a model described, and the one reader of the shop's
# order (owner, 2026-12-15, #80; docs/IMPORT.md, "The image order").
RSpec.describe Imports::ImageOrder do
  def sha(number) = format("%064x", number)

  def facts(kind: "statue", framing: "whole", position: "centre", fill: "large", detail: "none", view: "front", closer: nil, confidence: "high")
    described_class::Facts.new(
      kind: kind, framing: framing, position: position, fill: fill, detail: detail, view: view, closer_view_of: closer && sha(closer), confidence: confidence
    )
  end

  # A photo with the supplier's number; nil facts: the model said nothing usable.
  def photo(number, visual_hash: nil, described: true, **fields) = described_class::Photo.new(sha256: sha(number), visual_hash: visual_hash, facts: described ? facts(**fields) : nil)

  def close_up(number, detail, **fields) = photo(number, framing: "detail", detail: detail, fill: "large", **fields)

  def choice(photos, **places) = described_class.choose(photos, **places)

  describe "the first image" do
    it "prefers a centred, somewhat closer photo to a wide one with the statue at the edge" do
      photos = [ photo(1, framing: "whole", position: "left", fill: "small"), photo(2, framing: "most", position: "centre", fill: "large") ]

      expect(choice(photos).first).to eq(sha(2))
      expect(choice(photos).why_first).to eq("most of the statue, centred")
    end

    it "never takes a banner, and of two centred whole views the one in which the statue is larger" do
      photos = [ photo(1, kind: "graphic", framing: "none", position: "none", fill: "none", view: "none"), photo(2, fill: "medium"), photo(3, fill: "large") ]

      expect(choice(photos).first).to eq(sha(3))
      expect(choice(photos).why_first).to eq("the whole statue, centred")
    end

    it "takes the whole statue off centre where nothing is centred, before nothing at all" do
      photos = [ close_up(1, "face_upper_body"), photo(2, position: "right", fill: "small") ]

      expect(choice(photos).first).to eq(sha(2))
      expect(choice(photos).why_first).to eq("the whole statue, off centre")
    end

    it "keeps the supplier's earlier photo of two equally good ones" do
      photos = [ close_up(1, "prop"), photo(2), photo(3) ]

      expect(choice(photos).first).to eq(sha(2))
    end

    it "never takes a comparison picture, the packaging or a photo the model said nothing usable about" do
      photos = [
        photo(1, kind: "comparison"), photo(2, kind: "packaging"), photo(3, kind: "other"), photo(4, described: false), photo(5, position: "left", fill: "small")
      ]

      expect(choice(photos).first).to eq(sha(5))
    end

    it "chooses nothing, for neither place, where the model was not sure of a single photo" do
      photos = [ photo(1, confidence: "medium"), photo(2, confidence: "low"), close_up(3, "face_upper_body", confidence: "high") ]

      expect(choice(photos)).to have_attributes(first: nil, second: nil)
      expect(choice(photos)).to be_none
    end

    it "chooses nothing where every photo is a detail" do
      photos = [ close_up(1, "face_upper_body"), close_up(2, "prop"), close_up(3, "base") ]

      expect(choice(photos)).to be_none
    end

    it "takes a centred whole view only with confidence high, whatever its fill" do
      photos = [ photo(1, fill: "large", confidence: "medium"), photo(2, fill: "small") ]

      expect(choice(photos).first).to eq(sha(2))
    end

    it "does not take the image a person placed second" do
      photos = [ photo(1), photo(2, fill: "medium") ]

      expect(choice(photos, second: sha(1))).to have_attributes(first: sha(2), second: sha(1), why_second: nil)
    end
  end

  describe "the second image" do
    it "is a closer view of the first before a face, and most of the statue before a close-up" do
      photos = [
        photo(1, kind: "graphic"), photo(2, position: "left"), photo(3), close_up(4, "face_upper_body"), close_up(5, "prop", closer: 3),
        photo(6, framing: "most", closer: 3)
      ]

      expect(choice(photos)).to have_attributes(first: sha(3), second: sha(6), why_second: "a closer view of the first")
    end

    it "takes no closer view of the first that shows a foot, a leg or the base" do
      photos = [ photo(1), close_up(2, "foot_leg", closer: 1), close_up(3, "prop") ]

      expect(choice(photos).second).to eq(sha(3))
    end

    it "is a face before a prop close-up, a prop before another view, another view before the boots" do
      boots = close_up(2, "foot_leg")
      side = photo(3, view: "side")
      weapon = close_up(4, "prop")
      face = close_up(5, "face_upper_body")
      first = photo(1)

      expect(choice([ first, boots, side, weapon, face ]).second).to eq(sha(5))
      expect(choice([ first, boots, side, weapon ])).to have_attributes(second: sha(4), why_second: "a detail")
      expect(choice([ first, boots, side ])).to have_attributes(second: sha(3), why_second: "another view of the statue")
      expect(choice([ first, boots ])).to have_attributes(second: sha(2), why_second: "a close-up of a foot, a leg or the base")
    end

    it "is the side view, not the boots, beside five full views and a close-up of the boots (the owner's example)" do
      photos = [ photo(1), photo(2, fill: "medium"), photo(3, view: "side", position: "left"), photo(4, view: "back", fill: "small"), photo(5, view: "side"), close_up(6, "foot_leg") ]

      # Another side, centred first, then the larger statue, then the supplier's order.
      expect(choice(photos)).to have_attributes(first: sha(1), second: sha(5))
    end

    it "is the boots where beside the first there are only the boots and the base" do
      photos = [ photo(1), close_up(2, "foot_leg"), close_up(3, "base") ]

      expect(choice(photos).second).to eq(sha(2))
    end

    it "is another photo of the statue from the same side before a close-up of the base" do
      photos = [ photo(1), close_up(2, "base"), photo(3, fill: "medium") ]

      expect(choice(photos)).to have_attributes(second: sha(3), why_second: "another photo of the statue")
    end

    it "takes medium confidence, never low" do
      photos = [ photo(1), close_up(2, "face_upper_body", confidence: "low"), close_up(3, "prop", confidence: "medium") ]

      expect(choice(photos).second).to eq(sha(3))
    end

    it "follows a first image a person set: a closer view of it, else a face, else a full view from another side" do
      side = photo(6, view: "side")
      gallery = [ photo(1), photo(2, view: "side", fill: "medium"), close_up(3, "face_upper_body"), photo(4, view: "back") ]

      expect(choice([ *gallery, side, photo(7, framing: "most", view: "side", closer: 6) ], first: sha(6))).to have_attributes(first: sha(6), second: sha(7), why_first: nil)
      expect(choice([ *gallery, side ], first: sha(6)).second).to eq(sha(3))
      without_face = gallery.reject { |entry| entry.sha256 == sha(3) }
      expect(choice([ *without_face, side ], first: sha(6)).second).to eq(sha(1))
    end

    it "takes a closer view only of the first, not of another photo" do
      photos = [ photo(1), photo(2, view: "side"), close_up(3, "other", closer: 2), close_up(4, "face_upper_body") ]

      expect(choice(photos).second).to eq(sha(4))
    end

    it "is never the same file as the first, nor the same photo saved again" do
      print = FakeWorkspace.fingerprint(sha(1)).to_s
      first = photo(1, visual_hash: print)
      copy = photo(2, visual_hash: print, fill: "medium")
      photos = [ first, copy, close_up(3, "base") ]

      expect(choice(photos).second).to eq(sha(3))
      expect(choice([ first, photo(2, visual_hash: FakeWorkspace.fingerprint(Digest::SHA256.hexdigest("another photo")).to_s, fill: "medium"), close_up(3, "base") ]).second).to eq(sha(2))
    end

    it "keeps the second a person set" do
      photos = [ photo(1), close_up(2, "face_upper_body"), photo(3, view: "side") ]

      expect(choice(photos, second: sha(3))).to have_attributes(first: sha(1), second: sha(3), why_second: nil)
    end
  end

  describe ".arrange" do
    image = Struct.new(:name, :sha256, :status) do
      def approved? = status == "approved"
    end

    let(:gallery) do
      [ image.new("a", sha(1), "approved"), image.new("b", sha(2), "excluded"), image.new("c", sha(3), "approved"), image.new("d", sha(4), "manual_review"),
        image.new("e", sha(5), "approved"), image.new("f", sha(6), "approved") ]
    end

    def names(images) = images.map(&:name)

    it "is the supplier's order of the approved images where nothing is placed" do
      expect(names(described_class.arrange(gallery, first: nil, second: nil))).to eq(%w[a c e f])
    end

    it "puts the first at the front and the second behind it, the rest in the supplier's order" do
      expect(names(described_class.arrange(gallery, first: sha(5), second: sha(3)))).to eq(%w[e c a f])
    end

    it "never gives an image that is not approved, whatever the places hold" do
      expect(names(described_class.arrange(gallery, first: sha(2), second: sha(4)))).to eq(%w[a c e f])
    end

    it "ignores a place whose file no image has" do
      expect(names(described_class.arrange(gallery, first: sha(99), second: sha(6)))).to eq(%w[a f c e])
    end

    it "puts the image placed second behind the first image left where no first is placed: the supplier's first, placed second, gives way to the next" do
      expect(names(described_class.arrange(gallery, first: nil, second: sha(1)))).to eq(%w[c a e f])
    end

    it "moves one copy of a file the gallery has twice, and keeps the other in its place" do
      twice = [ *gallery, image.new("g", sha(5), "approved") ]

      expect(names(described_class.arrange(twice, first: sha(5), second: nil))).to eq(%w[e a c f g])
    end
  end
end
