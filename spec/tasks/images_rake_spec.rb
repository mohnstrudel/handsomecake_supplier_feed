require "rails_helper"
require "rake"
require "tmpdir"

# images:check on this machine's libvips, with real files: no FakeWorkspace.
# The image host is WebMock's; no request leaves the process.
RSpec.describe "rake images:check" do
  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  let(:supplier) { create(:fnc_supplier) }
  let(:listing) { create(:product, :published, supplier: supplier, original_title: "Elden Ring Messmer Statue") }
  let!(:prepared) { create(:prepared_product, supplier_product: listing) }
  let(:picture) { ImageFixtures.png(900, 1200, top: [ 200, 30, 30 ], bottom: [ 30, 30, 200 ]) }
  # A JPEG by its first bytes, and nothing libvips can read after them.
  let(:broken) { "\xFF\xD8\xFF\xE0".b + ("not a jpeg at all " * 20) }

  before do
    problem = Images::Processor.problem
    skip "libvips cannot be used on this machine: #{problem}" if problem
    Rake::Task["images:check"].reenable
  end

  # A gallery image of the listing as the content review and a person left
  # it, served by the image host the supplier row allows.
  def gallery_image(position, status: "approved", reviewed_status: status, reasons: [], decision: nil, body: picture, served: body, type: "image/png")
    url = "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products/#{listing.external_id}/#{position}/image.png?c=2"
    image = create(:product_image, product: listing, original_url: url, position: position)
    stub_request(:get, url).to_return(status: 200, body: served, headers: { "Content-Type" => type })
    create(
      :prepared_image, prepared_product: prepared, product_image: image, position: position, sha256: Digest::SHA256.hexdigest(body),
      status: status, reviewed_status: reviewed_status, reasons: reasons, decision: decision, decided_by: (decision && "admin"), decided_at: (decision && Time.current)
    )
    url
  end

  # [output, exit status]
  def check(env = { "PRODUCT" => listing.id.to_s })
    output = StringIO.new
    original_stdout = $stdout
    $stdout = output
    status = begin
      with_env(env) { Rake::Task["images:check"].invoke }
      0
    rescue SystemExit => e
      e.status
    end
    [ output.string, status ]
  ensure
    $stdout = original_stdout
    Rake::Task["images:check"].reenable
  end

  # Runs the block with the process's temporary directory in a fresh one,
  # and says what was left in it.
  def left_behind
    original = ENV["TMPDIR"]
    dir = Dir.mktmpdir("images-check-spec-")
    ENV["TMPDIR"] = dir
    yield
    Dir.glob("**/*", File::FNM_DOTMATCH, base: dir) - [ "." ]
  ensure
    original.nil? ? ENV.delete("TMPDIR") : ENV["TMPDIR"] = original
    FileUtils.rm_rf(dir) if dir
  end

  # { host => number of requests }
  def requests_by_host
    WebMock::RequestRegistry.instance.requested_signatures.hash.each_with_object(Hash.new(0)) { |(request, count), hosts| hosts[request.uri.host] += count }
  end

  it "fetches the approved images only, in gallery order, from the image host only, and says what libvips did with them" do
    first = gallery_image(1)
    left_out = gallery_image(2, reviewed_status: "approved", decision: "excluded", status: "excluded")
    excluded = gallery_image(3, status: "excluded", reasons: [ "explicit_nudity" ])
    minor = gallery_image(4, status: "manual_review", reasons: [ "possible_minor" ])
    second = gallery_image(5, status: "approved", reviewed_status: "manual_review", decision: "approved")
    unreviewed = "https://cdn11.bigcommerce.com/s-5s1ah0hhi7/images/stencil/original/products/#{listing.external_id}/6/image.png?c=2"
    create(:product_image, product: listing, original_url: unreviewed, position: 6)
    stub_request(:get, unreviewed).to_return(status: 200, body: picture, headers: { "Content-Type" => "image/png" })

    output, status = check

    expect(status).to eq(0)
    expect(requests_by_host).to eq("cdn11.bigcommerce.com" => 2)
    [ first, second ].each { |url| expect(a_request(:get, url)).to have_been_made.once }
    [ left_out, excluded, minor, unreviewed ].each { |url| expect(a_request(:get, url)).not_to have_been_made }
    expect(output).to include(
      "images:check for listing #{listing.id} (fnc #{listing.external_id}), prepared product #{prepared.id}: \"Elden Ring Messmer Statue\"",
      "Approved images: 2 of 5 in the gallery. Checking the first 2 (LIMIT=6). No other image is fetched."
    )
    expect(output).to match(/^  1\. image #{listing.images.find_by(position: 1).id}: [\d.]+ KB, fetched in \d+\.\d\d s; png 900 x 1200, read and scaled in \d+\.\d\d s to 900 x 1200 and 576 x 768$/)
    expect(output).to match(/^  2\. image #{listing.images.find_by(position: 5).id}: /)
    expect(output).to match(/^Contact sheet: 2 tiles, 1024 x 512, [\d.]+ KB, built in \d+\.\d\d s$/)
    expect(output).to match(/^Total: \d+\.\d\d s$/)
    expect(output).to match(/^libvips \d+\.\d+\.\d+/)
    expect(output).to match(/^(Peak memory of this process: \d+ MB \(VmHWM\)|Memory of this process at the end, not its peak: \d+ MB resident \(ps\)|Memory: cannot be measured on this machine\.)$/)
    expect(output).to include("Nothing was kept: the temporary files are gone. No model was asked.", "Result: libvips processed all 2 images and the contact sheet.")
  end

  it "takes no more than LIMIT images, and no more than one contact sheet holds" do
    urls = (1..4).map { |position| gallery_image(position) }

    output, = check("PRODUCT" => listing.id.to_s, "LIMIT" => "3")

    expect(output).to include("Checking the first 3 (LIMIT=3).")
    expect(a_request(:get, urls.last)).not_to have_been_made
    expect(check("PRODUCT" => listing.id.to_s, "LIMIT" => "12").first).to include("Checking the first 4: LIMIT=12 is more than one contact sheet holds (9).")
  end

  it "keeps no file, also when libvips cannot process an image, and then exits with 1" do
    gallery_image(1)
    gallery_image(2, body: broken, type: "image/jpeg")
    output = status = nil

    left = left_behind { output, status = check }

    expect(left).to eq([])
    expect(status).to eq(1)
    expect(output).to match(/^  2\. image \d+: \d+ Bytes, fetched in \d+\.\d\d s; libvips could not process it: libvips could not process original-\d+/)
    expect(output).to match(/^Contact sheet: 1 tile, 512 x 512/)
    expect(output).to include("Result: libvips could not process one file (above).")
  end

  it "keeps no file when everything worked either" do
    gallery_image(1)
    gallery_image(2)

    expect(left_behind { check }).to eq([])
  end

  it "writes nothing to the database but the image host's next request slot, and asks no model" do
    gallery_image(1)
    gallery_image(2)
    expect(Ai::Client).not_to receive(:new)
    written = []
    collect = ->(*, payload) { written << payload[:sql][/\A\s*(?:INSERT INTO|UPDATE|DELETE FROM)\s+"?(\w+)"?/i, 1] }

    ActiveSupport::Notifications.subscribed(collect, "sql.active_record") { check }

    expect(written.compact.uniq).to eq([ "http_throttles" ])
    expect(listing.images.pluck(:sha256)).to all(be_nil)
    expect(a_request(:any, /openai/)).not_to have_been_made
  end

  # #120: other bytes of the reviewed picture, named by the origin's hash.
  it "processes a file the CDN compressed again, where the origin names it by the hash the verdict keeps" do
    url = gallery_image(1, served: ImageFixtures.png(900, 1200, top: [ 0, 0, 0 ]))
    stub_request(:get, url).to_return(status: 200, body: ImageFixtures.png(900, 1200, top: [ 0, 0, 0 ]), headers: { "Content-Type" => "image/png", "ETag" => 'W/"957f4a68"' })
    prepared.images.sole.update_columns(origin_hash: "957f4a68")

    output, status = check

    expect(status).to eq(0)
    expect(output).not_to include("changed at the supplier")
    expect(output).to include("Contact sheet")
    expect(prepared.images.sole.reload.sha256).to eq(Digest::SHA256.hexdigest(picture))
  end

  it "does not process a file that is not the one the content review approved" do
    gallery_image(1, served: ImageFixtures.png(900, 1200, top: [ 0, 0, 0 ]))

    output, status = check

    expect(status).to eq(0)
    expect(output).to match(/^  1\. image \d+: [\d.]+ KB, fetched in \d+\.\d\d s; the file changed at the supplier after its content review: not processed$/)
    expect(output).to include("Result: libvips was not tried on an image")
    expect(output).not_to include("Contact sheet")
  end

  it "says that a download failed, which is not a failure of libvips" do
    url = gallery_image(1)
    stub_request(:get, url).to_return(status: 404, body: "")

    output, status = check

    expect(status).to eq(0)
    expect(output).to match(/^  1\. image \d+: could not be fetched: /)
  end

  it "fetches nothing when the listing has no approved image, and says how its images stand" do
    gallery_image(1, status: "excluded", reasons: [ "explicit_nudity" ])
    gallery_image(2, status: "manual_review", reasons: [ "possible_minor" ])

    output, status = check

    expect(status).to eq(0)
    expect(output).to include("The listing has no approved image (1 excluded, 1 manual review). Nothing was fetched: an image that is not approved is never fetched here.")
    expect(output).to match(/^libvips \d+\.\d+/)
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "fetches nothing of a product excluded for its content, approved images included" do
    gallery_image(1)
    prepared.update!(exclusion_reasons: [ { "code" => "explicit_content", "detail" => "explicit_sexual_act", "step" => "image_review" } ])

    output, = check

    expect(output).to include("The product was excluded for its content. Nothing of it is fetched.")
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "fetches nothing of a listing without a prepared product, and names the listing that counts for an older one" do
    other = create(:product, :published, supplier: supplier)
    older = create(:product, :published, supplier: supplier)
    prepared.sources.create!(product: older, role: "alias", source_url: older.source_url)

    expect(check("PRODUCT" => other.id.to_s).first).to include("Listing #{other.id} has no prepared product, so the content review has approved none of its images. Nothing was fetched.")
    expect(check("PRODUCT" => older.id.to_s).first).to include("Listing #{older.id} is an older listing of prepared product #{prepared.id}, whose images come from listing #{listing.id}: PRODUCT=#{listing.id}.")
    expect(check("PRODUCT" => "999999").first).to include("No listing has the ID 999999. Nothing was fetched.")
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "says how it is used when no listing is named" do
    output, status = check({})

    expect(output).to eq("Name one listing by its supplier product ID: bin/rails images:check PRODUCT=<id> [LIMIT=6]. Nothing was fetched.\n")
    expect(status).to eq(0)
    expect(check("PRODUCT" => listing.id.to_s, "LIMIT" => "0").first).to start_with("Name one listing")
  end

  it "fetches nothing and exits with 1 when libvips cannot be used" do
    gallery_image(1)
    allow(Images::Processor).to receive(:problem).and_return("libvips is not installed or cannot be loaded: Could not open library 'vips.42'")

    output, status = check

    expect(status).to eq(1)
    expect(output).to include("libvips cannot work here, so nothing was fetched.", "libvips cannot be used on this machine: libvips is not installed")
    expect(a_request(:any, //)).not_to have_been_made
  end
end
