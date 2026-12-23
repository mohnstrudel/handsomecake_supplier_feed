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

    it "is the listing's content_hash for a file the review knows by an earlier download and did not fetch" do
      known = prepare(listing(images: 1)).prepared.images.sole
      second = listing(images: 1)
      # The same file, hashed by an earlier download: the review knows its verdict and fetches nothing.
      second.images.sole.update_columns(sha256: known.sha256, sha256_at: Time.current, content_hash: "W/0f0f0f0f0f0f0f0f")
      factory = workspaces

      row = prepare(second.reload, workspaces: factory).prepared.images.sole

      expect(factory.opened.first.downloads).to be_empty
      expect(row).to have_attributes(sha256: known.sha256, status: "approved", origin_hash: "0f0f0f0f0f0f0f0f")
    end

    # No path of the review gives such a verdict today; the step does not rely on that.
    it "is not taken from content_hash for a verdict of another file than the one the listing's row names" do
      image = listing(images: 1).images.sole
      image.update_columns(sha256: "a" * 64, sha256_at: Time.current, content_hash: "0f0f0f0f0f0f0f0f")
      verdict = Ai::Tasks::ReviewGallery::Verdict.new(
        image: image, sha256: "b" * 64, status: "manual_review", reasons: [ "unclear_image" ], note: nil, basis: nil, decided_by: nil, source: :cache
      )
      review = instance_double(Ai::Tasks::ReviewGallery, call: Ai::Tasks::ReviewGallery::Result.new(verdicts: [ verdict ]))
      allow(Ai::Tasks::ReviewGallery).to receive(:new).and_return(review)

      row = prepare(image.product.reload).prepared.images.sole

      expect(row).to have_attributes(sha256: "b" * 64, origin_hash: nil)
    end

    it "is not taken from content_hash for an image whose file could not be fetched: nobody reviewed it" do
      product = listing(images: 1)
      image = product.images.sole
      image.update_columns(content_hash: "0f0f0f0f0f0f0f0f", sha256: Digest::SHA256.hexdigest("bytes of an earlier download"))

      prepared = prepare(product.reload, workspaces: workspaces(failures: { image.id => Http::Error.new("timeout") })).prepared

      expect(prepared.images.reload.sole).to have_attributes(status: "manual_review", reasons: [ "download_failed" ], sha256: image.sha256, origin_hash: nil)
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

  it "forgets the origin's hash with its file, keeps it with the same file, and takes the one a review states" do
    row = create(:prepared_image, origin_hash: "957f4a68fd580ac7")

    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row.origin_hash).to eq("957f4a68fd580ac7")

    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil, origin_hash: "0f0f0f0f0f0f0f0f")
    expect(row.origin_hash).to eq("0f0f0f0f0f0f0f0f")

    row.record_review(sha256: format("%064x", 99), status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row.origin_hash).to be_nil
  end
end
