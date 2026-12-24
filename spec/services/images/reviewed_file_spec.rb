require "rails_helper"

# Whether a fetched file is the one a content review approved (#120;
# docs/AI.md, "The reviewed file"): the supplier's CDN compresses a file
# again, so the bytes of one picture vary, and the hash the origin states
# for it does not.
RSpec.describe Images::ReviewedFile do
  let(:named) { Struct.new(:sha256, :origin_hash) }

  let(:reviewed_bytes) { "a" * 64 }
  let(:other_bytes) { "b" * 64 }

  describe ".origin_hash" do
    it "reads an ETag as the origin's and a CDN's weak form of it are compared" do
      {
        '"957f4a68fd580ac7e9c50cbdec36f172"' => "957f4a68fd580ac7e9c50cbdec36f172",
        'W/"957f4a68fd580ac7e9c50cbdec36f172"' => "957f4a68fd580ac7e9c50cbdec36f172",
        "957f4a68fd580ac7e9c50cbdec36f172" => "957f4a68fd580ac7e9c50cbdec36f172",
        # product_images.content_hash, as the synchronisation stored a weak one.
        "W/957f4a68fd580ac7e9c50cbdec36f172" => "957f4a68fd580ac7e9c50cbdec36f172",
        ' "abc-2" ' => "abc-2"
      }.each { |stated, hash| expect(described_class.origin_hash(stated)).to eq(hash) }
    end

    it "is nothing where nothing is stated" do
      [ nil, "", "  ", '""', 'W/""', "W/" ].each { |stated| expect(described_class.origin_hash(stated)).to be_nil }
    end

    it "keeps what tells two files apart: the case, and a letter that only looks like the weak mark" do
      expect(described_class.origin_hash('"ABC"')).to eq("ABC")
      expect(described_class.origin_hash('w/"abc"')).to eq("w/abc")
      expect(described_class.origin_hash('"Wabc"')).to eq("Wabc")
    end
  end

  describe ".same?" do
    def same?(reviewed, fetched) = described_class.same?(named.new(*reviewed), named.new(*fetched))

    it "is the file with the reviewed bytes, whatever the origin says" do
      expect(same?([ reviewed_bytes, nil ], [ reviewed_bytes, nil ])).to be(true)
      expect(same?([ reviewed_bytes, "etag-1" ], [ reviewed_bytes, "etag-2" ])).to be(true)
    end

    it "is a file with other bytes whose response states the hash the origin stated for the reviewed one" do
      expect(same?([ reviewed_bytes, "etag-1" ], [ other_bytes, "etag-1" ])).to be(true)
    end

    it "is not a file with other bytes for which the origin states another hash: the picture was replaced" do
      expect(same?([ reviewed_bytes, "etag-1" ], [ other_bytes, "etag-2" ])).to be(false)
    end

    it "is not a file with other bytes where the response states no hash" do
      expect(same?([ reviewed_bytes, "etag-1" ], [ other_bytes, nil ])).to be(false)
      expect(same?([ reviewed_bytes, "etag-1" ], [ other_bytes, "" ])).to be(false)
    end

    it "is not a file with other bytes where the verdict keeps no origin hash: the bytes decide alone" do
      expect(same?([ reviewed_bytes, nil ], [ other_bytes, "etag-1" ])).to be(false)
      expect(same?([ reviewed_bytes, nil ], [ other_bytes, nil ])).to be(false)
      expect(same?([ reviewed_bytes, "" ], [ other_bytes, "" ])).to be(false)
    end

    it "is never the file of a verdict that names no file" do
      expect(same?([ nil, "etag-1" ], [ other_bytes, "etag-1" ])).to be(false)
      expect(same?([ nil, nil ], [ nil, nil ])).to be(false)
    end
  end

  # Not known to be the reviewed file is not yet another picture: that takes a proof.
  describe ".another?" do
    let(:verdict) { Struct.new(:sha256, :origin_hash, :reviewed_url) }
    let(:image) { Struct.new(:original_url) }
    let(:address) { "https://cdn.example.com/images/stencil/original/products/7/11/a.jpg?c=2" }

    def another?(reviewed, fetched, at: address) = described_class.another?(verdict.new(*reviewed, address), named.new(*fetched), image.new(at))
    def same?(reviewed, fetched) = described_class.same?(named.new(*reviewed), named.new(*fetched))

    it "is a file with other bytes for which the origin states another hash than for the reviewed one, at the address the verdict was taken at" do
      expect(another?([ reviewed_bytes, "etag-1" ], [ other_bytes, "etag-2" ])).to be(true)
      expect(another?([ nil, "etag-1" ], [ other_bytes, "etag-2" ])).to be(true)
    end

    it "is not proven where a hash of the origin is missing on either side" do
      expect(another?([ reviewed_bytes, nil ], [ other_bytes, "etag-2" ])).to be(false)
      expect(another?([ reviewed_bytes, "etag-1" ], [ other_bytes, nil ])).to be(false)
      expect(another?([ reviewed_bytes, "" ], [ other_bytes, "" ])).to be(false)
    end

    it "is never the reviewed file: neither the same bytes under another hash, nor other bytes under the same" do
      expect(another?([ reviewed_bytes, "etag-1" ], [ reviewed_bytes, "etag-2" ])).to be(false)
      expect(another?([ reviewed_bytes, "etag-1" ], [ other_bytes, "etag-1" ])).to be(false)
    end

    it "is not proven at another address: another rendition of the image has other bytes and another hash, and so have other parameters" do
      [ address.sub("/stencil/original/", "/stencil/1280x1280/"), address.sub("?c=2", "?c=3"), address.sub("a.jpg", "b.jpg") ].each do |other|
        expect(another?([ reviewed_bytes, "etag-1" ], [ other_bytes, "etag-2" ], at: other)).to be(false), other
      end
    end

    it "is not proven where the verdict keeps no address" do
      [ nil, "" ].each do |none|
        expect(described_class.another?(verdict.new(reviewed_bytes, "etag-1", none), named.new(other_bytes, "etag-2"), image.new(address))).to be(false)
      end
    end

    it "is never what .same? is" do
      sides = [ reviewed_bytes, other_bytes, nil ].product([ "etag-1", "etag-2", nil ])
      sides.product(sides).each do |reviewed, fetched|
        expect(same?(reviewed, fetched) && another?(reviewed, fetched)).to be(false), [ reviewed, fetched ].inspect
      end
    end
  end

  describe ".reviewed_address?" do
    let(:verdict) { Struct.new(:reviewed_url) }
    let(:image) { Struct.new(:original_url) }

    it "is the address the verdict was taken at, to the letter" do
      expect(described_class.reviewed_address?(verdict.new("https://cdn.example.com/1.jpg?c=2"), image.new("https://cdn.example.com/1.jpg?c=2"))).to be(true)
      expect(described_class.reviewed_address?(verdict.new("https://cdn.example.com/1.jpg?c=2"), image.new("https://cdn.example.com/1.jpg?c=3"))).to be(false)
    end

    it "is none where the verdict keeps no address" do
      expect(described_class.reviewed_address?(verdict.new(nil), image.new("https://cdn.example.com/1.jpg"))).to be(false)
      expect(described_class.reviewed_address?(verdict.new(""), image.new(""))).to be(false)
      expect(described_class.reviewed_address?(verdict.new(nil), image.new(nil))).to be(false)
    end
  end

  # For an image no file of which is in hand: whether anything says that the file changed since its review.
  describe ".unchanged?" do
    let(:verdict) { Struct.new(:origin_hash, :listed_hash, :reviewed_url) }
    let(:image) { Struct.new(:content_hash, :original_url) }
    let(:address) { "https://cdn.example.com/1.jpg?c=2" }

    def unchanged?(origin, listed_then, listed_now, at: address) = described_class.unchanged?(verdict.new(origin, listed_then, address), image.new(listed_now, at))

    it "is the reviewed address with the hash the origin stated for the reviewed file, in the listing's spelling of it" do
      expect(unchanged?("etag-1", "etag-1", "etag-1")).to be(true)
      expect(unchanged?("etag-1", "etag-1", %(W/"etag-1"))).to be(true)
      # The listing stated none, or an older one, when the file was reviewed: what counts is the origin's.
      expect(unchanged?("etag-1", nil, "etag-1")).to be(true)
      expect(unchanged?("etag-1", "etag-0", "etag-1")).to be(true)
    end

    it "is not where the listing states another hash than the origin stated, also one it stated before" do
      expect(unchanged?("etag-1", "etag-1", "etag-2")).to be(false)
      expect(unchanged?("etag-1", nil, "etag-2")).to be(false)
      expect(unchanged?("etag-1", "etag-0", "etag-0")).to be(false)
    end

    it "is, where a hash is missing on either side, only what the listing stated when the file was reviewed: none then and none now included" do
      expect(unchanged?("etag-1", nil, nil)).to be(true)
      expect(unchanged?("etag-1", "", "")).to be(true)
      expect(unchanged?(nil, "etag-1", "etag-1")).to be(true)
      expect(unchanged?(nil, nil, nil)).to be(true)
      # A hash that appeared, went or became another is no evidence that nothing changed.
      expect(unchanged?("etag-1", "etag-1", nil)).to be(false)
      expect(unchanged?(nil, nil, "etag-1")).to be(false)
      expect(unchanged?(nil, "etag-1", nil)).to be(false)
      expect(unchanged?(nil, "etag-1", "etag-2")).to be(false)
    end

    it "is never at another address, or where the verdict keeps none" do
      expect(unchanged?("etag-1", "etag-1", "etag-1", at: "https://cdn.example.com/1.jpg?c=3")).to be(false)
      expect(unchanged?(nil, nil, nil, at: "https://cdn.example.com/1.jpg?c=3")).to be(false)
      expect(described_class.unchanged?(verdict.new("etag-1", "etag-1", nil), image.new("etag-1", address))).to be(false)
    end
  end

  describe ".shared" do
    it "names the hashes two different files are named by, and no other" do
      pairs = [ [ "a", "one" ], [ "b", "one" ], [ "c", "two" ], [ "c", "two" ], [ nil, "three" ], [ "d", "three" ], [ "e", nil ], [ "f", nil ], [ "g", "" ], [ "h", "" ] ]

      expect(described_class.shared(pairs)).to eq(%w[one])
      expect(described_class.shared([])).to eq([])
    end
  end
end
