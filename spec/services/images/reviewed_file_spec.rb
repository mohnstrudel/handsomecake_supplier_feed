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
end
