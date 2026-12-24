require "rails_helper"
require Rails.root.join("db/migrate/20261223180100_record_origin_hash_of_reviewed_images")

# The verdicts taken before prepared_images.origin_hash, reviewed_url and
# listed_hash existed (#120): the origin's hash is content_hash, and the
# address and the listing's hash the listing's, where the record of the
# step "image_review" proves that the review ran with them, and nowhere
# else. What is written is bound to the file it is written for.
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
    prepare(product.reload).prepared.tap { |prepared| prepared.images.update_all(origin_hash: nil, reviewed_url: nil, listed_hash: nil, seen_sha256: nil) }
  end

  def addresses(prepared) = prepared.images.reload.map(&:reviewed_url)
  def listed(prepared) = prepared.images.reload.map(&:listed_hash)

  def origins(prepared) = prepared.images.reload.map(&:origin_hash)
  def review(prepared) = prepared.steps.find_by!(name: "image_review")

  it "gives every verdict the listing's content_hash where the review's record holds for the input as it is, without the weak mark" do
    prepared = reviewed([ "957f4a68fd580ac7", "W/0f0f0f0f0f0f0f0f", nil ])
    written = %w[origin_hash reviewed_url listed_hash seen_sha256]
    before = prepared.images.reload.map { |row| row.attributes.except(*written) }

    migration.up

    expect(origins(prepared)).to eq([ "957f4a68fd580ac7", "0f0f0f0f0f0f0f0f", nil ])
    expect(listed(prepared)).to eq([ "957f4a68fd580ac7", "0f0f0f0f0f0f0f0f", nil ])
    expect(addresses(prepared)).to eq(prepared.supplier_product.images.map(&:original_url))
    expect(prepared.images.map(&:seen_sha256)).to eq(prepared.images.map(&:sha256)).and all(be_present)
    expect(prepared.images.reload.map { |row| row.attributes.except(*written) }).to eq(before)
    expect(prepared.images.map { |row| row.verdict.origin_hash }).to eq([ "957f4a68fd580ac7", "0f0f0f0f0f0f0f0f", nil ])
  end

  it "works the record's digest out as the step does" do
    prepared = reviewed(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
    product = prepared.supplier_product
    context = Imports::Context.new(prepared: prepared, product: product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
    rows = product.images.map { |image| [ image.id, image.image_key, image.original_url, image.content_hash ] }

    expect(migration.send(:digest, rows)).to eq(Imports::Steps::ReviewImages.new(context).fingerprint)
    expect(migration.send(:digest, rows)).to eq(review(prepared).input_fingerprint)
    pairs = [ [ "a", "one" ], [ "b", "one" ], [ "c", "two" ], [ "c", "two" ], [ nil, "three" ], [ "d", "three" ], [ "e", nil ], [ "f", nil ] ]
    expect(migration.send(:shared, pairs)).to eq(Images::ReviewedFile.shared(pairs)).and eq(%w[one])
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
    expect(addresses(replaced) + addresses(added) + addresses(removed)).to all(be_nil)
    expect(listed(replaced) + listed(added) + listed(removed)).to all(be_nil)
  end

  it "gives none where the image is at another address than the review ran with" do
    moved = reviewed(%w[957f4a68fd580ac7])
    image = moved.supplier_product.images.sole
    image.update_columns(original_url: image.original_url.sub("?", "-again?"))

    migration.up

    expect(origins(moved) + addresses(moved)).to all(be_nil)
  end

  # A host that states one ETag for all it serves vouches for no file.
  it "gives no hash that two different files of the listing share, the weak form included, and the address and the listing's statement all the same" do
    prepared = reviewed([ "957f4a68fd580ac7", "W/957f4a68fd580ac7", "0f0f0f0f0f0f0f0f" ])

    migration.up

    expect(origins(prepared)).to eq([ nil, nil, "0f0f0f0f0f0f0f0f" ])
    expect(listed(prepared)).to eq(%w[957f4a68fd580ac7 957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
    expect(addresses(prepared)).to all(be_present)
  end

  # The second review of #120: a process of the release before this one
  # that reviews an image after the migration ran leaves an origin hash
  # beside the SHA-256 of another file.
  it "binds what it writes to the file: once other code wrote another file's hash, the row knows nothing of it" do
    prepared = reviewed(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
    migration.up
    first, second = prepared.images.reload.to_a
    first_file = first.sha256

    # As the code before the columns did: the file's hash, and nothing else of them.
    PreparedImage.where(id: first.id).update_all(sha256: format("%064x", 7))

    expect(first.reload).to have_attributes(origin_hash: nil, reviewed_url: nil, listed_hash: nil, facts_hold?: false)
    expect(first.verdict.origin_hash).to be_nil
    expect(second.reload).to have_attributes(origin_hash: "0f0f0f0f0f0f0f0f", facts_hold?: true)
    # The hash is no longer taken for the new file's: other bytes under it are not the reviewed file.
    fetched = Struct.new(:sha256, :origin_hash).new(format("%064x", 8), "957f4a68fd580ac7")
    expect(Images::ReviewedFile.same?(first, fetched)).to be(false)
    expect(Images::ReviewedFile.unchanged?(first, first.product_image)).to be(false)

    # The window that is left: that code writes the first file again, and the row knows of it what it knew.
    PreparedImage.where(id: first.id).update_all(sha256: first_file)
    expect(first.reload).to have_attributes(origin_hash: "957f4a68fd580ac7", facts_hold?: true)
  end

  it "gives the hash to the same file listed twice" do
    prepared = reviewed(%w[957f4a68fd580ac7 957f4a68fd580ac7])
    prepared.images.update_all(sha256: prepared.images.first.sha256)

    migration.up

    expect(origins(prepared)).to eq(%w[957f4a68fd580ac7 957f4a68fd580ac7])
  end

  it "gives none where the review's record does not stand: failed, waiting, due again, or of a product without its listing" do
    failed, waiting, due, joined = Array.new(4) { |index| reviewed([ "eeee0000eeee000#{index}" ]) }
    review(failed).update!(status: "failed")
    review(waiting).update!(status: "blocked", blocked_reason: "ai_budget")
    review(due).update!(input_fingerprint: nil)
    joined.sources.update_all(role: "alias")

    migration.up

    expect([ failed, waiting, due, joined ].flat_map { |prepared| origins(prepared) + addresses(prepared) }).to all(be_nil)
  end

  it "leaves a verdict that names no file, and one that has an origin hash, as they are" do
    prepared = reviewed(%w[957f4a68fd580ac7 0f0f0f0f0f0f0f0f])
    unread, known = prepared.images.reload.to_a
    unread.update_columns(sha256: nil, status: "manual_review", reviewed_status: "manual_review", reasons: [ "download_failed" ])
    known.update!(origin_hash: "stated-by-a-response", reviewed_url: "https://cdn.example.com/kept.jpg")

    2.times { migration.up }

    expect(origins(prepared)).to eq([ nil, "stated-by-a-response" ])
    expect(addresses(prepared)).to eq([ unread.product_image.original_url, "https://cdn.example.com/kept.jpg" ])
    expect(listed(prepared)).to eq([ "957f4a68fd580ac7", nil ])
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
