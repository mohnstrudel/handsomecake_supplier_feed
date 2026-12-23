require "rails_helper"

# The visual fingerprints of photos reviewed before fingerprints existed
# (bin/rails imports:fingerprints). The image host is WebMock, the files are
# pictures the spec makes, and libvips makes the fingerprints.
RSpec.describe Imports::Fingerprints do
  let(:supplier) { create(:fnc_supplier) }
  let(:cdn) { "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products" }

  before { stub_fnc_robots }

  def picture(seed) = ImageFixtures.blocks(96, 72, seed: seed)
  def sha(bytes) = Digest::SHA256.hexdigest(bytes)

  # A prepared product with approved photos whose files the content review
  # hashed; the image host serves them. shop: whether it has a product of the shop.
  def product_with(*pictures, shop: true, **attributes)
    listing = create(:product, :published, supplier: supplier)
    prepared = create(:prepared_product, supplier_product: listing, **attributes)
    prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{5000 + prepared.id}", origin: "existing", linked_by: "owner@example.com") if shop
    pictures.each_with_index do |bytes, index|
      image = create(:product_image, product: listing, position: index, original_url: "#{cdn}/#{listing.id}/#{index}/photo.png?c=2", sha256: sha(bytes))
      stub_request(:get, image.original_url).to_return(body: bytes, headers: { "Content-Type" => "image/png" })
      create(:prepared_image, prepared_product: prepared, product_image: image, position: index, sha256: sha(bytes))
    end
    prepared.reload
  end

  def fill(**options) = described_class.new(**options).call
  def image_requests = WebMock::RequestRegistry.instance.times_executed(WebMock::RequestPattern.new(:get, %r{\Ahttps://cdn11\.bigcommerce\.com/}))

  def fingerprint_of(bytes)
    Tempfile.create([ "photo", ".png" ], binmode: true) do |file|
      file.write(bytes)
      file.flush
      Images::Processor.new.fingerprint(file.path)
    end
  end

  # The input digest of the step successor of a new listing.
  def successor_input(prepared)
    prepared = PreparedProduct.find(prepared.id)
    context = Imports::Context.new(
      prepared: prepared, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil
    )
    Imports::Steps::CompareSuccessor.new(context).fingerprint
  end

  it "makes the fingerprint of each approved photo of a product in the shop from its file, and writes nothing else" do
    prepared = product_with(picture(1), picture(2))
    supplier_rows = ProductImage.order(:id).map(&:attributes)
    rows = PreparedImage.order(:id).map { |row| row.attributes.except("visual_hash") }

    result = fill

    expect(result).to have_attributes(counts: include("made" => 2, "copied" => 0), last_id: prepared.images.last.id, left: 0, refused: nil)
    prints = prepared.images.reload.map { |row| Images::Fingerprint.parse(row.visual_hash) }
    expect(prints).to eq([ fingerprint_of(picture(1)), fingerprint_of(picture(2)) ])
    expect(prints.first).not_to be_alike(prints.last)
    expect(image_requests).to eq(2)
    expect(ProductImage.order(:id).map(&:attributes)).to eq(supplier_rows)
    expect(PreparedImage.order(:id).map { |row| row.attributes.except("visual_hash") }).to eq(rows)
    expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
    expect(AiRequest.count).to eq(0)
  end

  it "leaves out what cannot be the old side of a successor, or must not be fetched" do
    product_with(picture(1), shop: false)
    product_with(picture(2), exclusion_reasons: [ { "code" => "explicit_content", "detail" => "Excluded." } ])
    left_out = product_with(picture(3), picture(4))
    left_out.images.first.update!(status: "manual_review", reviewed_status: "manual_review")
    left_out.images.last.update!(visual_hash: FakeWorkspace.fingerprint(left_out.images.last.sha256).to_s)

    expect(fill.counts.values.sum).to eq(0)
    expect(image_requests).to eq(0)
  end

  it "makes a fingerprint of an earlier version again" do
    prepared = product_with(picture(1))
    prepared.images.sole.update!(visual_hash: "0:#{'0' * 16}:#{'0' * 96}")

    expect(fill.counts["made"]).to eq(1)
    expect(prepared.images.sole.reload.visual_hash).to start_with("#{Images::Fingerprint::VERSION}:")
  end

  it "takes the fingerprint of a row with the same file without a request" do
    done = product_with(picture(1))
    fill
    requests = image_requests
    same = product_with(picture(1))

    expect(fill.counts).to include("copied" => 1, "made" => 0)
    expect(image_requests).to eq(requests)
    expect(same.images.sole.visual_hash).to eq(done.images.sole.visual_hash)
  end

  it "goes on in slices: LIMIT, at most MAX_LIMIT, and AFTER" do
    prepared = product_with(picture(1), picture(2), picture(3))
    first, second, third = prepared.images.map(&:id)

    expect(fill(limit: 2)).to have_attributes(last_id: second, left: 1)
    expect(fill(after: second)).to have_attributes(last_id: third, left: 0, counts: include("made" => 1))
    expect(prepared.images.reload.map(&:visual_hash)).to all(be_present)
    expect(described_class.new(limit: 10_000).instance_variable_get(:@limit)).to eq(described_class::MAX_LIMIT)
    expect(first).to be < second
  end

  it "stores nothing for a file that changed, and goes on after a file that is gone or broken" do
    prepared = product_with(picture(1), "not a picture at all", picture(3), picture(4))
    changed, _broken, gone, fine = prepared.images.map(&:product_image)
    stub_request(:get, changed.original_url).to_return(body: picture(9), headers: { "Content-Type" => "image/png" })
    stub_request(:get, gone.original_url).to_return(status: 404)

    result = fill

    expect(result.counts).to include("changed" => 1, "unreadable" => 1, "gone" => 1, "made" => 1)
    expect(prepared.images.reload.map { |row| row.visual_hash.present? }).to eq([ false, false, false, true ])
    expect(fine.reload.sha256).to eq(sha(picture(4)))
    expect(result).to have_attributes(last_id: prepared.images.last.id, left: 0)
    expect(fill.counts.values_at("changed", "unreadable", "gone")).to eq([ 1, 1, 1 ])
  end

  # #120: the supplier's CDN compresses a file again; the picture and the
  # origin's hash stay.
  it "makes the fingerprint of a file the CDN compressed again, where the origin names it by the hash the verdict keeps, and moves no hash" do
    prepared = product_with(picture(1), picture(2), picture(3))
    same, unnamed, other = prepared.images.to_a
    prepared.images.each { |row| row.update_columns(origin_hash: "origin-#{row.position}") }
    stub_request(:get, same.product_image.original_url).to_return(body: picture(7), headers: { "Content-Type" => "image/png", "ETag" => 'W/"origin-0"' })
    stub_request(:get, unnamed.product_image.original_url).to_return(body: picture(8), headers: { "Content-Type" => "image/png" })
    stub_request(:get, other.product_image.original_url).to_return(body: picture(9), headers: { "Content-Type" => "image/png", "ETag" => '"another"' })

    result = fill

    expect(result.counts).to include("made" => 1, "changed" => 2)
    expect(prepared.images.reload.map { |row| row.visual_hash.present? }).to eq([ true, false, false ])
    expect(same.reload).to have_attributes(sha256: sha(picture(1)), origin_hash: "origin-0", visual_hash: fingerprint_of(picture(7)).to_s)
  end

  it "ends at a refusal by the image host, with no further request" do
    prepared = product_with(picture(1), picture(2), picture(3))
    first, refused, last = prepared.images.map(&:product_image)
    stub_request(:get, refused.original_url).to_return(status: 403)

    result = fill

    expect(result).to have_attributes(refused: be_present, last_id: prepared.images.first.id, left: 2)
    expect(result.counts["made"]).to eq(1)
    expect(a_request(:get, last.original_url)).not_to have_been_made
    expect(a_request(:get, first.original_url)).to have_been_made.once
  end

  it "makes the step successor due again for an open pair whose photos it fingerprinted" do
    old = closed_preorder(supplier: supplier, files: %w[front back side], prints: { "front" => nil, "back" => nil, "side" => nil })
    fresh = new_listing(supplier: supplier, files: %w[front-2 back-2 side-2], prints: { "front-2" => saved_again("front"), "back-2" => saved_again("back"), "side-2" => saved_again("side") })
    before = successor_input(fresh)
    # The stand-in image host serves the file the review hashed, and the
    # stand-in processor gives it the stand-in fingerprint of those bytes.
    host = Class.new do
      def call(image)
        Tempfile.create([ "photo", ".png" ], binmode: true) do |file|
          file.write(image.sha256)
          file.flush
          yield Images::Download::Result.new(image: image, path: file.path, sha256: image.sha256, byte_size: 64, content_type: "image/png")
        end
      end
    end
    processor = Object.new
    processor.define_singleton_method(:fingerprint) { |path| FakeWorkspace.fingerprint(File.read(path)) }

    expect(fill(download: ->(_supplier) { host.new }, processor: processor).counts["made"]).to eq(3)

    expect(successor_input(fresh)).not_to eq(before)
    expect(Imports::Successors::Evidence.call(old.reload, fresh.reload).carries).to eq("similar_photos")
  end
end
