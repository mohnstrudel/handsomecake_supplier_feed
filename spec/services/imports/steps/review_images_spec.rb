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
    prepared = prepare(product).prepared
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

  it "forgets a fingerprint with its file when the review records another one" do
    row = create(:prepared_image, visual_hash: FakeWorkspace.fingerprint(format("%064x", 1)).to_s)

    row.record_review(sha256: row.sha256, status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row.visual_hash).to be_present

    row.record_review(sha256: format("%064x", 99), status: "approved", reasons: [], note: nil, image_review: nil)
    expect(row.visual_hash).to be_nil
  end
end
