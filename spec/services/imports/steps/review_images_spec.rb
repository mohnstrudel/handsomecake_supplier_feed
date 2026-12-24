require "rails_helper"

# The visual fingerprint the content review stores with every file it
# fetched (owner, 2026-12-13; docs/IMPORT.md, "A successor listing"). What
# the review decides is specified in preparation_spec.rb and
# spec/services/ai/tasks/review_gallery_spec.rb.
RSpec.describe Imports::Steps::ReviewImages do
  let(:supplier) { create(:fnc_supplier) }

  before do
    seed_ai_prices
    store_rate
    stub_openai_pipeline
  end

  def listing(images: 3) = supplier_listing(supplier: supplier, images: images, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
  def expected(row) = FakeWorkspace.fingerprint(row.sha256).to_s

  # Workspaces that hand out the stand-in and remember it.
  def workspaces(**options)
    opened = []
    factory = Object.new
    factory.define_singleton_method(:open) do |_supplier, &block|
      workspace = FakeWorkspace.new(**options)
      opened << workspace
      block.call(workspace)
    end
    factory.define_singleton_method(:opened) { opened }
    factory
  end

  it "stores a fingerprint for every file it fetched, whatever the review found, with no request beyond the review's" do
    stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "excluded", "exposed_genitals" ], 3 => [ "uncertain", "possible_minor" ]))
    factory = workspaces
    product = listing

    prepared = prepare(product, workspaces: factory).prepared

    rows = prepared.images.reload
    expect(rows.map(&:status)).to eq(%w[approved excluded manual_review])
    expect(rows.map(&:visual_hash)).to eq(rows.map { |row| expected(row) })
    workspace = factory.opened.first
    expect(workspace.fingerprinted).to match_array(product.images.map(&:id))
    expect(workspace.downloads).to match_array(product.images.map(&:id))
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map { |request| request.uri.host }.uniq).to eq([ "api.openai.com" ])
  end

  it "keeps the fingerprint on a later review that fetches nothing" do
    product = listing
    prepared = prepare(product, workspaces: workspaces(origins: product.images.to_h { |image| [ image.id, %("origin-#{image.id}") ] })).prepared
    before = prepared.images.reload.map(&:visual_hash)
    factory = workspaces

    prepare(prepared, workspaces: factory, force: %w[image_review])

    expect(factory.opened.first.downloads).to be_empty
    expect(prepared.images.reload.map(&:visual_hash)).to eq(before)
    expect(before).to all(be_present)
  end

  it "takes the fingerprint from another row with the same file where it fetched nothing" do
    first = listing(images: 1)
    known = prepare(first).prepared.images.sole
    second = listing(images: 1)
    # The same file, hashed by an earlier download: the review knows its verdict and fetches nothing.
    second.images.sole.update_columns(sha256: known.sha256, sha256_at: Time.current)
    factory = workspaces

    row = prepare(second, workspaces: factory).prepared.images.sole

    expect(factory.opened.first.downloads).to be_empty
    expect(row).to have_attributes(sha256: known.sha256, visual_hash: known.visual_hash)
  end

  it "empties the fingerprint when the file changes, and stores the new file's" do
    product = listing(images: 1)
    prepared = prepare(product).prepared
    old = prepared.images.sole.visual_hash
    image = product.images.sole
    image.update_columns(sha256: nil, content_hash: "another-etag")

    prepare(prepared.reload, workspaces: workspaces(files: { image.id => "the file saved again" }))

    row = prepared.images.reload.sole
    expect(row.sha256).to eq(Digest::SHA256.hexdigest("the file saved again"))
    expect(row.visual_hash).to eq(expected(row))
    expect(row.visual_hash).not_to eq(old)
  end

  it "stores none for a file libvips cannot read, and the stated one where a workspace says so" do
    product = listing(images: 2)
    first, second = product.images.order(:position).to_a
    stated = Images::Fingerprint.new(version: "1", bits: 0xF0F0_F0F0_F0F0_F0F0, tone: Array.new(48, 128))

    prepared = prepare(product, workspaces: workspaces(unreadable: [ first.id ], fingerprints: { second.id => stated })).prepared

    expect(prepared.images.reload.map(&:visual_hash)).to eq([ nil, stated.to_s ])
  end

  # #120; docs/AI.md, "The reviewed file".
  describe "the hash the origin states for a reviewed file" do
    def origins(product) = product.images.to_h { |image| [ image.id, %("origin-#{image.id}") ] }

    it "is kept with the verdict: that of the response which delivered the reviewed bytes, strong or weak" do
      product = listing(images: 2)
      stated = { product.images.first.id => '"957f4a68fd580ac7"', product.images.last.id => 'W/"0f0f0f0f0f0f0f0f"' }

      prepared = prepare(product, workspaces: workspaces(origins: stated)).prepared

      expect(prepared.images.reload.map(&:origin_hash)).to eq(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
      expect(prepared.images.map { |row| row.verdict.origin_hash }).to eq(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
      expect(product.images.reload.flat_map { |image| image.attributes.values }).not_to include("957f4a68fd580ac7")
    end

    it "is nothing where the response stated none, and the bytes decide alone" do
      prepared = prepare(listing(images: 1)).prepared

      expect(prepared.images.reload.sole).to have_attributes(origin_hash: nil, status: "approved")
    end

    it "stays on a later review, which fetches only the file whose verdict keeps none" do
      product = listing(images: 2)
      first, second = product.images.to_a
      prepared = prepare(product.reload, workspaces: workspaces(origins: { first.id => '"957f4a68fd580ac7"' })).prepared
      expect(prepared.images.reload.map(&:origin_hash)).to eq([ "957f4a68fd580ac7", nil ])
      factory = workspaces(origins: { second.id => 'W/"0f0f0f0f0f0f0f0f"' })
      openai_requests.clear

      prepare(prepared, workspaces: factory, force: %w[image_review])

      expect(factory.opened.first.downloads).to eq([ second.id ])
      expect(prepared.images.reload.map(&:origin_hash)).to eq(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
      expect(asked).not_to include("content_review")
    end

    # The listing's content_hash is read at most every IMAGE_CHECK_TTL: it may name a file the supplier has replaced since.
    it "is never the listing's content_hash: a file the review knows by an earlier download and did not fetch has none" do
      known = prepare(listing(images: 1)).prepared.images.sole
      second = listing(images: 1)
      second.images.sole.update_columns(sha256: known.sha256, sha256_at: Time.current, content_hash: "W/0f0f0f0f0f0f0f0f")
      factory = workspaces

      row = prepare(second.reload, workspaces: factory).prepared.images.sole

      expect(factory.opened.first.downloads).to be_empty
      expect(row).to have_attributes(sha256: known.sha256, status: "approved", origin_hash: nil)
    end

    it "stays the response's on a later run, whatever the listing states: a file the listing's old hash names is not the reviewed one" do
      product = listing(images: 2)
      first = product.images.first
      # The listing was read before the supplier replaced the pictures.
      product.images.each { |image| image.update_columns(content_hash: "old-hash-#{image.id}") }
      stated = product.images.to_h { |image| [ image.id, %("new-hash-#{image.id}") ] }
      prepared = prepare(product, workspaces: workspaces(origins: stated)).prepared
      added = create(:product_image, product: product, position: 9)

      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(origins: stated.merge(added.id => '"added"')))

      row = prepared.images.reload.detect { |image| image.product_image_id == first.id }
      expect(row.origin_hash).to eq("new-hash-#{first.id}")
      old = FakeWorkspace.new(files: { first.id => "the old picture, never reviewed" }, origins: { first.id => %("old-hash-#{first.id}") })
      expect(Images::ReviewedFile.same?(row, old.fetch(first.reload))).to be(false)
    end

    # #120, the review's nit 8: a host that states one ETag for all its pictures vouches for none.
    it "is nothing for the files of a listing that share one hash, and stays with the others" do
      product = listing(images: 3)
      one, two, three = product.images.to_a
      shared = { one.id => '"static"', two.id => 'W/"static"', three.id => '"origin-3"' }

      prepared = prepare(product, workspaces: workspaces(origins: shared)).prepared

      expect(prepared.images.reload.map(&:origin_hash)).to eq([ nil, nil, "origin-3" ])
    end

    it "stays where the same file is listed twice under one hash" do
      product = listing(images: 2)
      one, two = product.images.to_a

      prepared = prepare(product, workspaces: workspaces(files: { one.id => "one picture", two.id => "one picture" }, origins: { one.id => '"same"', two.id => '"same"' })).prepared

      expect(prepared.images.reload.map(&:origin_hash)).to eq(%w[same same])
    end

    it "is not taken from content_hash for an image whose file could not be fetched: nobody reviewed it" do
      product = listing(images: 1)
      image = product.images.sole
      image.update_columns(content_hash: "0f0f0f0f0f0f0f0f", sha256: Digest::SHA256.hexdigest("bytes of an earlier download"))

      prepared = prepare(product.reload, workspaces: workspaces(failures: { image.id => Http::Error.new("timeout") })).prepared

      expect(prepared.images.reload.sole).to have_attributes(status: "manual_review", reasons: [ "download_failed" ], sha256: image.sha256, origin_hash: nil)
    end

    it "is not taken from the response of a file that could not be read: nobody reviewed it" do
      product = listing(images: 1)
      image = product.images.sole

      prepared = prepare(product, workspaces: workspaces(unreadable: [ image.id ], origins: { image.id => '"957f4a68fd580ac7"' })).prepared

      expect(prepared.images.reload.sole).to have_attributes(status: "manual_review", reasons: [ "unreadable_image" ], origin_hash: nil)
    end

    it "keeps verdict, hash, decision and fingerprint of a file the CDN compressed again, and asks no model" do
      stub_openai_pipeline("content_review" => openai_review(1 => "approved", 2 => [ "uncertain", "suggestive_pose" ]))
      product = listing(images: 2)
      prepared = prepare(product, workspaces: workspaces(origins: origins(product))).prepared
      undecided = prepared.images.reload.last
      Imports::Decisions.new(prepared, by: "anna@example.com").decide_image(undecided, "approved")
      before = prepared.images.reload.map { |row| row.attributes.slice("sha256", "origin_hash", "status", "decision", "visual_hash", "image_review_id") }
      # A later download delivered the compressed files, and a new image makes the review due.
      product.images.each { |image| image.update_columns(sha256: Digest::SHA256.hexdigest("compressed #{image.id}")) }
      added = create(:product_image, product: product, position: 9)
      compressed = workspaces(
        files: product.images.to_h { |image| [ image.id, "compressed #{image.id}" ] },
        origins: product.images.to_h { |image| [ image.id, %(W/"origin-#{image.id}") ] }.merge(added.id => '"origin-added"')
      )
      openai_requests.clear

      result = prepare(prepared.reload, workspaces: compressed)

      expect(result.ran).to include("image_review")
      expect(asked.count("content_review")).to eq(1)
      expect(openai_text(openai_requests.find { |body| openai_schema(body) == "content_review" })).to eq("Single image. Its number is 1.")
      rows = prepared.images.reload
      expect(rows.first(2).map { |row| row.attributes.slice("sha256", "origin_hash", "status", "decision", "visual_hash", "image_review_id") }).to eq(before)
      expect(rows.last).to have_attributes(product_image_id: added.id, origin_hash: "origin-added")
    end
  end

  it "forgets a fingerprint with its file when the review records another one" do
    row = create(:prepared_image, visual_hash: FakeWorkspace.fingerprint(format("%064x", 1)).to_s)

    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row.visual_hash).to be_present

    row.record_review(sha256: format("%064x", 99), status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row.visual_hash).to be_nil
  end

  it "keeps the origin's hash a row has while its file is the same, takes the one a response states for it, and forgets it with its file" do
    row = create(:prepared_image, origin_hash: nil)

    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil, origin_hash: "957f4a68fd580ac7")
    expect(row.origin_hash).to eq("957f4a68fd580ac7")

    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row.origin_hash).to eq("957f4a68fd580ac7")

    # The origin states another hash for the very bytes: a file compressed again will carry that one.
    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil, origin_hash: "0f0f0f0f0f0f0f0f")
    expect(row.origin_hash).to eq("0f0f0f0f0f0f0f0f")

    row.record_review(sha256: format("%064x", 98), status: "approved", reasons: [], note: nil, image_review: nil, origin_hash: "1e1e1e1e1e1e1e1e")
    expect(row.origin_hash).to eq("1e1e1e1e1e1e1e1e")

    row.record_review(sha256: format("%064x", 99), status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row.origin_hash).to be_nil
  end

  it "keeps the address a verdict was taken at and what the listing stated there, and takes what a review states" do
    row = create(:prepared_image)

    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil, reviewed_url: "https://cdn.example.com/a.jpg", listed_hash: "etag-1")
    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row).to have_attributes(reviewed_url: "https://cdn.example.com/a.jpg", listed_hash: "etag-1")

    # At an address the listing states what it states there: none is a statement too.
    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil, reviewed_url: "https://cdn.example.com/b.jpg")
    expect(row).to have_attributes(reviewed_url: "https://cdn.example.com/b.jpg", listed_hash: nil)

    # Another file without an address: nothing is known of where it is.
    row.record_review(sha256: format("%064x", 97), status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row).to have_attributes(reviewed_url: nil, listed_hash: nil)
  end

  # A process of the release before the columns writes a file's hash and
  # knows none of them: what the row knew is of the file before.
  it "counts what a row knows of its file only for that file" do
    row = create(:prepared_image)
    row.record_review(
      sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil, origin_hash: "etag-1", reviewed_url: "https://cdn.example.com/a.jpg", listed_hash: "etag-1"
    ).save!
    reviewed = row.sha256
    expect(row.reload).to have_attributes(origin_hash: "etag-1", reviewed_url: "https://cdn.example.com/a.jpg", listed_hash: "etag-1", seen_sha256: reviewed, facts_hold?: true)

    PreparedImage.where(id: row.id).update_all(sha256: format("%064x", 96))

    expect(row.reload).to have_attributes(origin_hash: nil, reviewed_url: nil, listed_hash: nil, facts_hold?: false)
    expect(row.verdict.origin_hash).to be_nil
    expect(row.read_attribute(:origin_hash)).to eq("etag-1")

    # The next review writes them anew, for the file it saw.
    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil, reviewed_url: "https://cdn.example.com/a.jpg").save!
    expect(row.reload).to have_attributes(origin_hash: nil, reviewed_url: "https://cdn.example.com/a.jpg", listed_hash: nil, facts_hold?: true)

    # And a fact written any other way is of the file the row names: what the row knew of another file goes.
    PreparedImage.where(id: row.id).update_all(sha256: format("%064x", 95))
    expect(row.reload.facts_hold?).to be(false)
    row.update!(origin_hash: "etag-2")
    expect(row.reload).to have_attributes(origin_hash: "etag-2", reviewed_url: nil, listed_hash: nil, seen_sha256: row.sha256, facts_hold?: true)

    row.update!(listed_hash: "etag-2")
    expect(row.reload).to have_attributes(origin_hash: "etag-2", listed_hash: "etag-2")
  end

  it "notes where the reviewed file was seen, and changes nothing else of the row" do
    row = create(:prepared_image, origin_hash: "etag-1", reviewed_url: "https://cdn.example.com/a.jpg")
    before = row.attributes.except(*PreparedImage::FACTS, "seen_sha256")

    row.seen_at(reviewed_url: "https://cdn.example.com/a.jpg", origin_hash: nil, listed_hash: "etag-1")
    expect(row).to have_attributes(reviewed_url: "https://cdn.example.com/a.jpg", origin_hash: "etag-1", listed_hash: "etag-1", seen_sha256: row.sha256)

    # A hash speaks of the file at one address: it is not carried to another one.
    row.seen_at(reviewed_url: "https://cdn.example.com/b.jpg", origin_hash: nil, listed_hash: "etag-1")
    expect(row).to have_attributes(reviewed_url: "https://cdn.example.com/b.jpg", origin_hash: nil, listed_hash: "etag-1", seen_sha256: row.sha256)

    row.seen_at(reviewed_url: "https://cdn.example.com/b.jpg", origin_hash: "etag-2", listed_hash: nil)
    expect(row).to have_attributes(origin_hash: "etag-2", listed_hash: nil)
    expect(row.attributes.except(*PreparedImage::FACTS, "seen_sha256")).to eq(before)
  end
end
