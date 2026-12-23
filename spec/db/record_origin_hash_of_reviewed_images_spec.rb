require "rails_helper"
require Rails.root.join("db/migrate/20261223100100_record_origin_hash_of_reviewed_images")

# The verdicts taken before prepared_images.origin_hash existed (#120): the
# origin's hash is content_hash where the record of the step "image_review"
# proves that the review ran with it, and nowhere else.
RSpec.describe RecordOriginHashOfReviewedImages do
  let(:migration) { described_class.new.tap { |instance| instance.verbose = false } }
  let(:supplier) { create(:fnc_supplier) }

  before do
    seed_ai_prices
    store_rate
    stub_openai_pipeline
  end

  # A product reviewed as before #120: its verdicts keep no origin hash.
  def reviewed(content_hashes)
    product = supplier_listing(supplier: supplier, images: content_hashes.size, original_title: "Elden Ring Messmer Statue #{content_hashes.join}", studio: "Dragon Studio")
    product.images.zip(content_hashes) { |image, content_hash| image.update_columns(content_hash: content_hash) }
    prepare(product.reload).prepared.tap { |prepared| prepared.images.update_all(origin_hash: nil) }
  end

  def origins(prepared) = prepared.images.reload.map(&:origin_hash)
  def review(prepared) = prepared.steps.find_by!(name: "image_review")

  it "gives every verdict the listing's content_hash where the review's record holds for the input as it is, without the weak mark" do
    prepared = reviewed([ "957f4a68fd580ac7", "W/0f0f0f0f0f0f0f0f", nil ])
    before = prepared.images.reload.map { |row| row.attributes.except("origin_hash") }

    migration.up

    expect(origins(prepared)).to eq([ "957f4a68fd580ac7", "0f0f0f0f0f0f0f0f", nil ])
    expect(prepared.images.reload.map { |row| row.attributes.except("origin_hash") }).to eq(before)
    expect(prepared.images.map { |row| row.verdict.origin_hash }).to eq([ "957f4a68fd580ac7", "0f0f0f0f0f0f0f0f", nil ])
  end

  it "works the record's digest out as the step does" do
    prepared = reviewed(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
    product = prepared.supplier_product
    context = Imports::Context.new(prepared: prepared, product: product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
    rows = product.images.map { |image| [ image.id, image.image_key, image.original_url, image.content_hash ] }

    expect(migration.send(:digest, rows)).to eq(Imports::Steps::ReviewImages.new(context).fingerprint)
    expect(migration.send(:digest, rows)).to eq(review(prepared).input_fingerprint)
    expect(%w["abc" W/"abc" W/abc abc].map { |stated| migration.send(:origin_hash, stated) }.uniq).to eq([ Images::ReviewedFile.origin_hash('"abc"') ])
    expect([ nil, "", 'W/""' ].map { |stated| migration.send(:origin_hash, stated) }).to all(be_nil)
  end

  it "gives none where the listing states another hash than the review ran with, a picture more or a picture less" do
    replaced = reviewed(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
    replaced.supplier_product.images.first.update_columns(content_hash: "another-etag")
    added = reviewed(%w[aaaa0000aaaa0000])
    create(:product_image, product: added.supplier_product, position: 9, content_hash: "bbbb0000bbbb0000")
    removed = reviewed(%w[cccc0000cccc0000 dddd0000dddd0000])
    removed.supplier_product.images.last.destroy!

    migration.up

    expect(origins(replaced) + origins(added) + origins(removed)).to all(be_nil)
  end

  it "gives none where the review's record does not stand: failed, waiting, due again, or of a product without its listing" do
    failed, waiting, due, joined = Array.new(4) { |index| reviewed([ "eeee0000eeee000#{index}" ]) }
    review(failed).update!(status: "failed")
    review(waiting).update!(status: "blocked", blocked_reason: "ai_budget")
    review(due).update!(input_fingerprint: nil)
    joined.sources.update_all(role: "alias")

    migration.up

    expect([ failed, waiting, due, joined ].flat_map { |prepared| origins(prepared) }).to all(be_nil)
  end

  it "leaves a verdict that names no file, and one that has an origin hash, as they are" do
    prepared = reviewed(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
    unread, known = prepared.images.reload.to_a
    unread.update_columns(sha256: nil, status: "manual_review", reviewed_status: "manual_review", reasons: [ "download_failed" ])
    known.update_columns(origin_hash: "stated-by-a-response")

    2.times { migration.up }

    expect(origins(prepared)).to eq([ nil, "stated-by-a-response" ])
  end

  # What the migration is for: the picture is shown again, and no model is
  # asked about what was reviewed.
  it "lets a file the CDN compressed again be shown as the reviewed picture, and one the origin names otherwise not" do
    prepared = reviewed(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
    product = prepared.supplier_product
    first, second = product.images.to_a
    migration.up
    product.update!(features: [ "A second head" ])
    compressed = workspaces_with(
      files: { first.id => "compressed again", second.id => "compressed again too" },
      origins: { first.id => 'W/"957f4a68fd580ac7"', second.id => '"0f0f0f0f0f0f0f0f"' }
    )
    openai_requests.clear

    prepare(prepared.reload, workspaces: compressed)

    expect(asked).to eq(%w[product_analysis])
    expect(prepared.steps.find_by!(name: "analysis")).to be_succeeded

    product.update!(features: [ "A third head" ])
    replaced = workspaces_with(files: { first.id => "another picture" }, origins: { first.id => '"another-etag"', second.id => '"0f0f0f0f0f0f0f0f"' })
    openai_requests.clear

    prepare(prepared.reload, workspaces: replaced)

    expect(openai_requests).to be_empty
    expect(prepared.steps.find_by!(name: "analysis")).to have_attributes(status: "blocked", blocked_reason: "picture_changed")
  end
end
