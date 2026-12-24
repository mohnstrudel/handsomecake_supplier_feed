require "rails_helper"

# What a run of the content review may do to a verdict the product has of an
# image (#120; docs/AI.md, "A verdict that stands"). The supplier's CDN
# delivers other bytes of the same picture, a model answers twice in two
# ways, a download fails now and then, and the same picture is listed at
# another rendition for one reading. None of that may undo what a review or
# a person found, and none of it may leave an approval on a file nobody
# reviewed. Two invariants, asserted for every case of the table below:
#
# 1. Nothing gets milder without proof: a verdict is replaced only by one
#    that is as strict or stricter, unless the picture is proven to be
#    another (a file that arrived and can be read, at the address the
#    verdict was taken at, both hashes of the origin known and different).
# 2. Nothing is approved whose bytes were not reviewed, or of which no file
#    is in hand while the listing says that it changed. A person's decision
#    keeps to it as well: what it approves is the reviewed file.
module StandingVerdictTable
  # One case: where the image is now, what the listing states for it, what
  # the last download of it delivered, and what the review's fetch gives.
  Case = Data.define(:address, :listing, :last, :fetch, :response, :file) do
    def to_s
      found = fetch == :failed ? "the download fails" : "the file #{fetch == :ok ? 'arrives' : 'arrives and cannot be read'} (#{file} bytes, hash of the response: #{response})"
      "address #{address}, the listing's hash #{listing}, last download #{last}: #{found}"
    end
  end

  # same: the address the verdict was taken at; moved: other parameters;
  # rendition: another rendition of the same image, as the adapter names it.
  ADDRESSES = %i[same moved rendition].freeze
  # What the listing stated for the image when it was reviewed, and what it
  # states now; "o" is what the response of the reviewed file stated. Per
  # whether the verdict keeps the origin's hash.
  LISTINGS = {
    true => {
      same: %w[o o], stale: %w[l l], other: %w[o x], none: [ nil, nil ], appeared_same: [ nil, "o" ], appeared_other: [ nil, "x" ], gone: [ "o", nil ]
    },
    false => { same: %w[l l], other: %w[l x], none: [ nil, nil ], appeared: [ nil, "x" ], gone: [ "l", nil ] }
  }.freeze
  # The listings that do not say that the file changed since its review:
  # the hash is the origin's for the reviewed file, or, where one of the
  # two is unknown, what the listing stated then (none included).
  UNCHANGED = { true => %i[same none appeared_same], false => %i[same none] }.freeze
  # The hash the response states, against the one the verdict keeps.
  RESPONSES = { true => %i[same other none], false => %i[stated none] }.freeze
  STATED = { same: %(W/"o"), other: %("x"), stated: %("r"), none: nil }.freeze

  def self.cases(hash)
    ADDRESSES.product(LISTINGS.fetch(hash).keys).flat_map do |address, listing|
      # The listing's row forgets its download with its address and with a
      # hash that became another: none since, or one that delivered the
      # reviewed bytes. Otherwise the reviewed bytes, or others at a later
      # download (which is how a later step finds a picture that changed).
      lasts = address != :same || listing == :other ? %i[none reviewed] : %i[reviewed other]
      lasts.flat_map do |last|
        arrived = %i[ok unreadable].product(RESPONSES.fetch(hash), %i[same other]).map do |fetch, response, file|
          Case.new(address: address, listing: listing, last: last, fetch: fetch, response: response, file: file)
        end
        [ Case.new(address: address, listing: listing, last: last, fetch: :failed, response: nil, file: nil) ] + arrived
      end
    end
  end

  def self.unchanged?(found, hash) = found.address == :same && UNCHANGED.fetch(hash).include?(found.listing)
  # The reviewed file: its bytes, or the file the origin names by the hash it stated then.
  def self.reviewed_file?(found, hash) = found.file == :same || (hash && found.response == :same)
  def self.proof?(found, hash) = found.fetch == :ok && found.address == :same && hash && found.response == :other && found.file == :other

  # Whether the review asks for the file at all.
  def self.asked_for?(found, hash, held_back)
    known = found.last == :reviewed && unchanged?(found, hash)
    held_back ? (hash || found.last == :reviewed) && !known : !(hash && known)
  end

  # The table: :stands (the row as it was), :judged (the verdict of the
  # file that arrived), :person (nobody reviewed what is there now).
  def self.expected(found, hash, held_back)
    return :stands unless asked_for?(found, hash, held_back)

    case found.fetch
    when :failed then held_back || unchanged?(found, hash) ? :stands : :person
    when :unreadable then held_back || (unchanged?(found, hash) && reviewed_file?(found, hash)) ? :stands : :person
    else
      if reviewed_file?(found, hash) then :stands
      elsif proof?(found, hash) || !held_back then :judged
      else :stands
      end
    end
  end

  # How much a verdict holds back, written out here a second time.
  def self.strictness(status, reasons)
    return 0 if status == "approved"
    return reasons.intersect?(%w[possible_minor sexualised_minor]) ? 2 : 1 if status == "manual_review"

    reasons.intersect?(%w[explicit_sexual_act tentacle_sexual_act sexualised_minor]) ? 4 : 3
  end
end

RSpec.describe "A verdict the product has of an image" do
  let(:supplier) { create(:fnc_supplier) }
  let(:admin) { "owner@example.com" }

  # The verdict the product has: the model's first answer about the image,
  # and a person's decision where there is one.
  stored = {
    "approved by the review" => { answer: "approved", held_back: false },
    "approved by a person, where the review could not make it out" => { answer: %w[uncertain unclear_image], decision: "approved", held_back: false },
    "undecided" => { answer: %w[uncertain unclear_image], held_back: true },
    "possibly of a minor" => { answer: %w[uncertain possible_minor], held_back: true },
    "excluded by the review" => { answer: %w[excluded exposed_genitals], held_back: true },
    "excluded for a sexualised minor, and the product with it" => { answer: %w[excluded sexualised_minor], held_back: true },
    "left out by a person" => { answer: "approved", decision: "excluded", held_back: true }
  }.freeze
  # The model's answer, should it be asked again, and what follows from it.
  answers = {
    "approved" => [ "approved", "approved", [] ],
    "excluded" => [ %w[excluded sexualised_minor], "excluded", %w[sexualised_minor] ],
    "undecided" => [ %w[uncertain unclear_image], "manual_review", %w[unclear_image] ]
  }.freeze

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
  end

  def sha(text) = Digest::SHA256.hexdigest(text)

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

  # The model answers about the first image what it is told to, and approves the second.
  def model_says(answer)
    stub_openai_pipeline("content_review" => ->(body) { openai_review(review_numbers(body).index_with { |number| number == 1 ? answer : "approved" }) })
  end

  # A product of two images with a verdict of each: of the first the one
  # the example is about, the second approved, with the origin's hash and
  # the bytes of its last download.
  # listed: the listing states for each image the hash its origin states.
  def product_with(stored, hash:, listed: false)
    @count = @count.to_i + 1
    listing = supplier_listing(
      supplier: supplier, images: 2, external_id: "standing-#{@count}", original_title: "Elden Ring Messmer the Impaler #{@count} 1/6 Scale Statue",
      franchise: "Elden Ring", character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6"
    )
    first, second = listing.images.to_a
    listing.images.each { |image| image.update_columns(content_hash: "origin-#{image.id}") } if listed
    model_says(stored.fetch(:answer))
    prepared = prepare(listing, workspaces: workspaces(origins: { second.id => %("origin-#{second.id}") }.merge(hash ? { first.id => %("origin-#{first.id}") } : {}))).prepared
    row = prepared.images.reload.detect { |image| image.product_image_id == first.id }
    if stored[:decision]
      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row, stored[:decision])
      prepare(PreparedProduct.find(prepared.id))
    end
    [ PreparedProduct.find(prepared.id), first, second ]
  end

  def row_of(prepared, image) = PreparedImage.find_by!(prepared_product_id: prepared.id, product_image_id: image.id)
  # The verdict, without what the row knows of where its file was seen.
  def kept(row) = row.attributes.except("updated_at", "position", "visual_hash", *PreparedImage::FACTS, "seen_sha256")
  # The stand-in notes a file as downloaded once it delivered it.
  def asked_for?(factory, image) = factory.opened.last.downloads.include?(image.id)
  def notes(prepared) = codes(prepared.steps.find_by!(name: "image_review").reasons("notes"))
  def timeout(image) = { image.id => Http::RequestFailedError.new("timeout", url: image.original_url) }

  # The table is the product of: the stored verdict (7), whether it keeps
  # the origin's hash (2), the address (3), the listing's hash then and now
  # (7, or 5 without the origin's hash), the last download (2 or 3), and
  # what the fetch gives (failed, or a file that can or cannot be read, by
  # the hash of its response and its bytes). One example per stored verdict
  # runs its cases one after another, each in a transaction of its own that
  # is rolled back: only the step runs, with the stand-ins of the model and
  # of the image host.
  describe "for every stored verdict and everything a run can find" do
    table = StandingVerdictTable

    def undone
      ActiveRecord::Base.transaction(requires_new: true) do
        yield
        raise ActiveRecord::Rollback
      end
    end

    def review(prepared, workspace)
      prepared = PreparedProduct.find(prepared.id)
      context = Imports::Context.new(
        prepared: prepared, product: prepared.supplier_product, client: model_client, workspace: workspace, ai_blocker: nil,
        now: Time.current, random: nil, directory: nil
      )
      Imports::Steps::ReviewImages.new(context).call
    end

    # The product as its review left it, at an address the adapter gives
    # an image: the original rendition. listed: what the listing stated
    # for the image then.
    def reviewed_product(was, hash:, listed:)
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", studio: "Dragon Studio")
      first, second = listing.images.to_a
      first.update_columns(original_url: "https://cdn.example.com/images/stencil/original/products/77/#{first.id}/statue__1.jpg?c=2", content_hash: listed)
      prepared = Imports::Intake.call(listing)
      @answer = was.fetch(:answer)
      review(prepared, FakeWorkspace.new(origins: { second.id => %("second") }.merge(hash ? { first.id => %("o") } : {})))
      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row_of(prepared, first), was[:decision]) if was[:decision]
      [ prepared, first.id, second.id ]
    end

    # The supplier's side as the case says, through the listing's own
    # rule of what its row forgets, and the workspace of the run.
    def world(found, first, second_id, hash:, reviewed:)
      url = { same: first.original_url, moved: first.original_url.sub("?c=2", "?c=3"), rendition: first.original_url.sub("/stencil/original/", "/stencil/1280x1280/") }
      first.update!(original_url: url.fetch(found.address), content_hash: StandingVerdictTable::LISTINGS.fetch(hash).fetch(found.listing).last)
      raise "the listing's row kept a download it should have forgotten" if (found.address != :same || found.listing == :other) && first.sha256
      raise "the listing's row forgot a download" if found.address == :same && found.listing != :other && first.sha256 != reviewed

      first.update_columns(sha256: { reviewed: reviewed, other: sha("a later download"), none: nil }.fetch(found.last), sha256_at: Time.current)
      FakeWorkspace.new(
        origins: { second_id => %("second"), first.id => StandingVerdictTable::STATED[found.response] }.compact,
        files: found.file == :other ? { first.id => "other bytes" } : {},
        failures: found.fetch == :failed ? { first.id => Http::RequestFailedError.new("timeout", url: first.original_url) } : {},
        unreadable: found.fetch == :unreadable ? [ first.id ] : []
      )
    end

    def outcome(row, before)
      return :person if row.reviewed_status == "manual_review" && row.reasons.intersect?(%w[download_failed unreadable_image])

      kept(row) == before ? :stands : :judged
    end

    before do
      stub_openai_pipeline("content_review" => ->(body) { openai_review(review_numbers(body).index_with { |number| number == 1 ? @answer : "approved" }) })
    end

    stored.each do |verdict, was|
      [ true, false ].each do |hash|
        cases = table.cases(hash)
        expected = cases.map { |found| table.expected(found, hash, was[:held_back]) }.tally

        it "#{verdict}, #{hash ? 'with' : 'without'} the hash of the origin: #{cases.size} cases, of which it stands in #{expected[:stands].to_i}, " \
           "the file that arrived is judged in #{expected[:judged].to_i}, and a person looks in #{expected[:person].to_i}" do
          wrong = []
          sampled = false
          # The settings as one request reads them: once.
          groups = cases.group_by { |found| table::LISTINGS.fetch(hash).fetch(found.listing).first }
          FeedSettings::Store.with_snapshot do
            groups.each do |listed, group|
            undone do
              prepared, first_id, second_id = reviewed_product(was, hash: hash, listed: listed)
              before_row = row_of(prepared, ProductImage.find(first_id))
              before = kept(before_row)
              reviewed = before_row.sha256

              group.each do |found|
                wanted = table.expected(found, hash, was[:held_back])
                # The mildest answer is the one that tests both invariants. That a stricter one counts
                # as well where the file is judged is shown once per listing: every answer costs requests.
                every = wanted == :judged && !sampled
                sampled ||= every
                (every ? answers.keys : %w[approved]).each do |name|
                  answer, status, reasons = answers.fetch(name)
                  undone do
                    first = ProductImage.find(first_id)
                    workspace = world(found, first, second_id, hash: hash, reviewed: reviewed)
                    @answer = answer
                    openai_requests.clear

                    review(prepared, workspace)

                    row = row_of(prepared, first)
                    arrived = workspace.fetched(first)
                    says = ->(message) { wrong << "#{found}, the model would say #{name}: #{message}" }
                    got = outcome(row, before)
                    says.call("expected #{wanted}, got #{got} (#{row.status} #{row.reasons.inspect})") unless got == wanted

                    # 1. Nothing gets milder without proof.
                    unless table.proof?(found, hash)
                      milder = table.strictness(row.status, row.reasons) < table.strictness(before_row.status, before_row.reasons)
                      milder ||= row.sha256 == reviewed && table.strictness(row.reviewed_status, row.reasons) < table.strictness(before_row.reviewed_status, before_row.reasons)
                      says.call("milder without proof: #{before_row.status} #{before_row.reasons.inspect} became #{row.status} #{row.reasons.inspect}") if milder
                    end

                    # 2. Nothing is approved whose bytes were not reviewed, or of which no file is in hand while the listing says that it changed.
                    if row.status == "approved"
                      if arrived && found.fetch == :ok
                        its = row.sha256 == arrived.sha256 || (table.reviewed_file?(found, hash) && row.sha256 == reviewed)
                        says.call("approved, and the row does not name the file that arrived") unless its
                        says.call("approved, and no review has the file") unless ImageReview.exists?(sha256: row.sha256)
                      else
                        stands = before_row.status == "approved" && row.sha256 == reviewed && table.unchanged?(found, hash)
                        stands &&= table.reviewed_file?(found, hash) if arrived
                        says.call("approved without a file in hand that was reviewed, though the listing says that it changed or another file arrived") unless stands
                      end
                    end

                    # The same picture is not paid for twice, and a file that holds an image back is asked for only where something could be learnt.
                    says.call("the model was #{'not ' if wanted == :judged}asked") unless asked.include?("content_review") == (wanted == :judged)
                    says.call("the file was #{'not ' unless arrived}asked for") unless arrived.present? == (found.fetch != :failed && table.asked_for?(found, hash, was[:held_back]))

                    # What the row knows of its file: where the reviewed file was seen, or where the judged one arrived.
                    now = [ first.original_url, table::LISTINGS.fetch(hash).fetch(found.listing).last ]
                    case got
                    when :stands
                      seen = arrived && found.fetch == :ok && table.reviewed_file?(found, hash)
                      says.call("the address the reviewed file arrived at is not kept: #{row.reviewed_url}") if seen && [ row.reviewed_url, row.listed_hash ] != now
                      says.call("the address moved without the file") if !seen && [ row.reviewed_url, row.listed_hash ] != [ before_row.reviewed_url, before_row.listed_hash ]
                      # A hash speaks of the file at one address: seen at another one without a hash, the row has none.
                      stated = seen && (arrived.origin_hash || found.address != :same) ? arrived.origin_hash : before_row.origin_hash
                      says.call("the hash of the origin is #{row.origin_hash.inspect}, not #{stated.inspect}") if hash && row.origin_hash != stated
                    when :judged
                      says.call("the verdict is not the model's: #{row.status} #{row.reasons.inspect}") unless [ row.reviewed_status, row.status, row.reasons, row.decision ] == [ status, status, reasons, nil ]
                      says.call("the row does not know its file") unless [ row.sha256, row.reviewed_url, row.listed_hash, row.origin_hash ] == [ arrived.sha256, *now, arrived.origin_hash ]
                    when :person
                      says.call("a person's case keeps something of the file that was reviewed") unless [ row.sha256, row.decision, row.reviewed_url, row.origin_hash ].all?(&:nil?)
                    end
                  end
                end
              end
            end
            sampled = false
            end
          end

          expect(wrong.first(12)).to be_empty, "#{wrong.size} wrong:\n#{wrong.first(12).join("\n")}"
        end
      end
    end

    it "is the whole product of its dimensions, and names a proof only for a file that arrived at the reviewed address under another hash" do
      with, without = table.cases(true), table.cases(false)

      # 3 addresses x 7 listings x 2 last downloads x (1 failed fetch + 2 x 3 x 2 files); without the origin's hash 5 listings and 2 x 2 x 2 files.
      expect(with.size).to eq(3 * 7 * 2 * 13)
      expect(without.size).to eq(3 * 5 * 2 * 9)
      expect(with.uniq.size + without.uniq.size).to eq(with.size + without.size)
      expect(with.select { |found| table.proof?(found, true) }.map { |found| [ found.address, found.fetch, found.response, found.file ] }.uniq).to eq([ %i[same ok other other] ])
      expect(without.select { |found| table.proof?(found, false) }).to be_empty
      # No rendition and no moved address is ever a proof, nor a reason for a milder verdict of what is held back.
      expect((with + without).reject { |found| found.address == :same }.map { |found| table.expected(found, true, true) }.uniq).to eq([ :stands ])
    end
  end

  describe "what is no verdict of a picture" do
    it "is an image no file could be had of: it is reviewed once its file can be fetched, like a new one" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      first = listing.images.first
      model_says("approved")
      prepared = prepare(listing, workspaces: workspaces(failures: timeout(first))).prepared
      expect(row_of(prepared, first)).to have_attributes(status: "manual_review", reasons: %w[download_failed], reviewed_url: nil)

      prepare(prepared.reload, force: %w[image_review])

      expect(row_of(prepared, first)).to have_attributes(status: "approved", reasons: [], sha256: sha("bytes of image #{first.id}"), reviewed_url: first.original_url)
    end

    it "is such an image also where an earlier download left its hash on the listing's row" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      first = listing.images.first
      first.update_columns(sha256: sha("bytes of image #{first.id}"), sha256_at: Time.current)
      model_says("approved")
      prepared = prepare(listing, workspaces: workspaces(failures: timeout(first))).prepared
      expect(row_of(prepared, first)).to have_attributes(status: "manual_review", reasons: %w[download_failed], sha256: first.sha256)

      prepare(prepared.reload, force: %w[image_review])

      expect(row_of(prepared, first)).to have_attributes(status: "approved", reasons: [])
    end

    it "except where a person left that image out: their word stands, at another address too, until they take it back" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      first = listing.images.first
      model_says("approved")
      prepared = prepare(listing, workspaces: workspaces(failures: timeout(first))).prepared
      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row_of(prepared, first), "excluded")
      before = kept(row_of(prepared, first))

      prepare(PreparedProduct.find(prepared.id), force: %w[image_review])
      expect(kept(row_of(prepared, first))).to eq(before)

      first.update!(original_url: first.original_url.sub("?", "-again?"))
      prepare(PreparedProduct.find(prepared.id))
      expect(kept(row_of(prepared, first))).to eq(before)

      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row_of(prepared, first), nil)
      prepare(PreparedProduct.find(prepared.id), force: %w[image_review])
      expect(row_of(prepared, first)).to have_attributes(status: "approved", decision: nil, reviewed_url: first.original_url)
    end
  end

  describe "a file that holds the image back" do
    it "is not asked for where the last download delivered the reviewed bytes and the present review has it: nothing could be learnt" do
      prepared, first, second = product_with(stored.fetch("possibly of a minor"), hash: true)
      before = kept(row_of(prepared, first))
      factory = workspaces(origins: { first.id => %("another-origin"), second.id => %("origin-#{second.id}") })

      prepare(prepared, workspaces: factory, force: %w[image_review])

      expect(asked_for?(factory, first)).to be(false)
      expect(asked_for?(factory, second)).to be(false)
      expect(kept(row_of(prepared, first))).to eq(before)
    end
  end

  # The second review of #120: an approval survived for a file nobody had
  # reviewed, where the one download of the review timed out after the
  # synchronisation had read another hash or another address.
  describe "an approval, while the file cannot be had" do
    it "stands where nothing says that the file changed: the reviewed address, and no other hash in the listing" do
      prepared, first, = product_with(stored.fetch("approved by the review"), hash: true, listed: true)
      before = row_of(prepared, first)
      # A later step met other bytes: the review asks for the file again.
      first.update_columns(sha256: sha("a download in between"), sha256_at: Time.current)

      prepare(prepared, workspaces: workspaces(failures: timeout(first)), force: %w[image_review])

      expect(row_of(prepared, first).attributes.except("updated_at")).to eq(before.attributes.except("updated_at"))
      expect(notes(prepared)).to include("images_not_fetched")
      expect(prepared.reload.state).to eq("ready")
    end

    it "stands where the verdict keeps no hash and the listing states the one it stated, in the weak form the synchronisation stored" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      first = listing.images.first
      first.update_columns(content_hash: "W/957f4a68fd580ac7")
      model_says("approved")
      prepared = prepare(listing).prepared
      expect(row_of(prepared, first)).to have_attributes(status: "approved", origin_hash: nil, listed_hash: "957f4a68fd580ac7")

      prepare(prepared, workspaces: workspaces(failures: timeout(first)), force: %w[image_review])

      expect(row_of(prepared, first)).to have_attributes(status: "approved", sha256: sha("bytes of image #{first.id}"))
      expect(notes(prepared)).to include("images_not_fetched")
    end

    it "stands where neither side knows a hash, at the reviewed address, while the listing states none as before" do
      prepared, first, = product_with(stored.fetch("approved by the review"), hash: false)
      expect(row_of(prepared, first)).to have_attributes(origin_hash: nil, listed_hash: nil, reviewed_url: first.original_url)

      prepare(prepared, workspaces: workspaces(failures: timeout(first)), force: %w[image_review])

      expect(row_of(prepared, first)).to have_attributes(status: "approved", sha256: sha("bytes of image #{first.id}"))
      expect(prepared.reload.state).to eq("ready")
    end

    {
      "the listing states another hash for the address" => ->(image) { image.update!(content_hash: "replaced") },
      "the listing states a hash where it stated none, and the verdict keeps none" => ->(image) { image.update!(content_hash: "appeared") },
      "the listing states none any more" => ->(image) { image.update!(content_hash: nil) },
      "the image is at another address" => ->(image) { image.update!(original_url: image.original_url.sub("?", "-new-upload?")) },
      "the image is at another address, with another hash" => ->(image) { image.update!(original_url: image.original_url.sub("?", "-new-upload?"), content_hash: "replaced") }
    }.each do |what, change|
      it "does not stand where #{what}: nobody reviewed what is there now, and a person looks" do
        unknown = what.include?("keeps none")
        prepared, first, = product_with(stored.fetch("approved by the review"), hash: !unknown, listed: !unknown)
        expect(prepared.state).to eq("ready")
        change.call(first.reload)
        model_says("approved")
        openai_requests.clear

        # The step is due by its input: the synchronisation read the change.
        result = prepare(prepared, workspaces: workspaces(failures: timeout(first)))

        expect(result.ran).to include("image_review")
        expect(asked).not_to include("content_review")
        expect(row_of(prepared, first)).to have_attributes(
          status: "manual_review", reviewed_status: "manual_review", reasons: %w[download_failed], sha256: nil, decision: nil, origin_hash: nil, reviewed_url: nil
        )
        expect(notes(prepared)).not_to include("images_not_fetched")
        expect(prepared.reload.state).to eq("review")
        expect(codes(prepared.review_reasons)).to include("images_need_review")

        # Once the host answers, the file is reviewed like a new one.
        prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: { first.id => "a wholly new picture" }), force: %w[image_review])

        expect(asked).to include("content_review")
        expect(row_of(prepared, first)).to have_attributes(status: "approved", sha256: sha("a wholly new picture"), reviewed_url: first.reload.original_url)
      end
    end

    it "does not carry a person's approval over to a file they did not see" do
      prepared, first, = product_with(stored.fetch("approved by a person, where the review could not make it out"), hash: true, listed: true)
      expect(row_of(prepared, first)).to have_attributes(status: "approved", decision: "approved")
      first.reload.update!(content_hash: "replaced")

      prepare(prepared, workspaces: workspaces(failures: timeout(first)))

      expect(row_of(prepared, first)).to have_attributes(status: "manual_review", reasons: %w[download_failed], decision: nil, decided_by: nil, sha256: nil)
    end

    it "keeps what holds an image back, whatever the listing says: a failed download is no finding" do
      prepared, first, = product_with(stored.fetch("possibly of a minor"), hash: true, listed: true)
      before = kept(row_of(prepared, first))
      first.reload.update!(original_url: first.original_url.sub("?", "-again?"), content_hash: "replaced")
      model_says("approved")

      prepare(prepared, workspaces: workspaces(failures: timeout(first)))

      expect(kept(row_of(prepared, first))).to eq(before)
      expect(row_of(prepared, first).approval_refusal).to include("minor")
      expect(notes(prepared)).to include("images_not_fetched")
    end
  end

  # An approved picture replaced by a file libvips cannot read went round
  # for good: the review kept the approval, the next step found another
  # file and made the review due, and no reason reached a person.
  describe "an approved picture replaced by a file that cannot be read" do
    def runs(prepared, factory, times)
      times.times.map { prepare(PreparedProduct.find(prepared.id), workspaces: factory).ran }
    end

    it "ends as a person's case in the run that reviews it, and no later run does anything" do
      prepared, first, second = product_with(stored.fetch("approved by the review"), hash: true, listed: true)
      first.reload.update!(content_hash: "replaced")
      prepared.supplier_product.update!(original_title: "#{prepared.supplier_product.original_title} (new wording)")
      broken = workspaces(origins: { first.id => %("replaced"), second.id => %("origin-#{second.id}") }, files: { first.id => "broken" }, unreadable: [ first.id ])

      ran = runs(prepared, broken, 6)

      expect(ran.first).to include("image_review")
      expect(ran.drop(1)).to all(be_empty)
      expect(row_of(prepared, first)).to have_attributes(status: "manual_review", reasons: %w[unreadable_image], sha256: nil)
      expect(PreparedProduct.find(prepared.id)).to have_attributes(state: "review")
      expect(codes(PreparedProduct.find(prepared.id).review_reasons)).to include("images_need_review")
      expect(Imports::Pipeline.new(PreparedProduct.find(prepared.id), ai_blocker: nil).due_step).to be_nil
    end

    it "ends the same where the listing says nothing yet and a later step is the one that meets the file" do
      prepared, first, second = product_with(stored.fetch("approved by the review"), hash: true, listed: true)
      prepared.supplier_product.update!(original_title: "#{prepared.supplier_product.original_title} (new wording)")
      broken = workspaces(origins: { first.id => %("replaced"), second.id => %("origin-#{second.id}") }, files: { first.id => "broken" }, unreadable: [ first.id ])

      ran = runs(prepared, broken, 6)

      # The step that shows the photos finds another file and waits; the review of the next run settles it.
      expect(ran.first).not_to include("image_review")
      expect(ran.second).to include("image_review")
      expect(ran.drop(2)).to all(be_empty)
      expect(row_of(prepared, first)).to have_attributes(status: "manual_review", reasons: %w[unreadable_image], sha256: nil)
      expect(PreparedProduct.find(prepared.id)).to have_attributes(state: "review")
      expect(prepared.steps.reload.pluck(:blocked_reason)).not_to include("picture_changed")
    end
  end

  describe "a picture proven to be another" do
    it "is one whose file arrived at the reviewed address under another hash of the origin: it is reviewed as a new picture, and may be milder" do
      prepared, first, second = product_with(stored.fetch("excluded by the review"), hash: true, listed: true)
      first.reload.update!(content_hash: "replaced")
      model_says("approved")

      prepare(prepared, workspaces: workspaces(origins: { first.id => %("replaced"), second.id => %("origin-#{second.id}") }, files: { first.id => "another picture" }))

      expect(row_of(prepared, first)).to have_attributes(status: "approved", sha256: sha("another picture"), origin_hash: "replaced", listed_hash: "replaced")
    end

    it "is not one that cannot be read: what holds the image back stands" do
      prepared, first, second = product_with(stored.fetch("excluded by the review"), hash: true, listed: true)
      before = kept(row_of(prepared, first))
      first.reload.update!(content_hash: "replaced")

      prepare(prepared, workspaces: workspaces(origins: { first.id => %("replaced"), second.id => %("origin-#{second.id}") }, files: { first.id => "another picture" }, unreadable: [ first.id ]))

      expect(kept(row_of(prepared, first))).to eq(before)
    end
  end

  # The address names no picture: the adapter's key does, and the row is
  # its. The reviewed file is known by its bytes or by the origin's hash
  # wherever it arrives, and the row then keeps where.
  describe "the reviewed file at another address" do
    it "is no other picture: new rules that would approve it do not lift its exclusion, and the row learns the address" do
      prepared, first, = product_with(stored.fetch("excluded for a sexualised minor, and the product with it"), hash: true)
      before = row_of(prepared, first)
      first.reload.update!(original_url: first.original_url.sub("?", "-again?"))
      stub_const("Ai::ContentRules::VERSION", "#{Ai::ContentRules::VERSION}-next")
      model_says("approved")

      prepare(prepared, workspaces: workspaces(origins: { first.id => %("origin-#{first.id}") }))

      expect(asked).to include("content_review")
      expect(kept(row_of(prepared, first))).to eq(kept(before))
      expect(row_of(prepared, first)).to have_attributes(reviewed_url: first.original_url, origin_hash: before.origin_hash)
      expect(prepared.reload.state).to eq("excluded")
    end

    it "is no other picture where the origin states the hash it stated for the reviewed file, whatever the bytes" do
      prepared, first, = product_with(stored.fetch("left out by a person"), hash: true)
      before = kept(row_of(prepared, first))
      first.reload.update!(original_url: first.original_url.sub("?", "-again?"))
      model_says("approved")
      openai_requests.clear

      prepare(prepared, workspaces: workspaces(files: { first.id => "other bytes" }, origins: { first.id => %(W/"origin-#{first.id}") }))

      expect(asked).not_to include("content_review")
      expect(kept(row_of(prepared, first))).to eq(before)
      expect(row_of(prepared, first)).to have_attributes(decision: "excluded", reviewed_url: first.original_url)
    end

    it "is found there again: a file compressed again at the new address is the reviewed one, and another hash there is the proof" do
      prepared, first, second = product_with(stored.fetch("possibly of a minor"), hash: true)
      before = kept(row_of(prepared, first))
      stated = { first.id => %("origin-#{first.id}"), second.id => %("origin-#{second.id}") }
      first.reload.update!(original_url: first.original_url.sub("?", "-again?"))
      prepare(prepared, workspaces: workspaces(origins: stated))
      expect(row_of(prepared, first)).to have_attributes(reviewed_url: first.original_url)
      model_says("approved")
      openai_requests.clear

      # The gallery changes, so the review is due, and the CDN compressed the file again, as a later download found.
      create(:product_image, product: prepared.supplier_product, position: 2)
      first.update_columns(sha256: sha("compressed again"), sha256_at: Time.current)
      factory = workspaces(origins: stated.merge(first.id => %(W/"origin-#{first.id}")), files: { first.id => "compressed again" })
      prepare(PreparedProduct.find(prepared.id), workspaces: factory)

      expect(asked_for?(factory, first)).to be(true)
      expect(kept(row_of(prepared, first))).to eq(before)
      expect(row_of(prepared, first).approval_refusal).to include("minor")

      # The supplier replaces the picture there: the listing and the origin state another hash, for other bytes.
      first.reload.update!(content_hash: "another-origin")
      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(origins: stated.merge(first.id => %("another-origin")), files: { first.id => "another picture" }))

      expect(row_of(prepared, first)).to have_attributes(status: "approved", sha256: sha("another picture"), origin_hash: "another-origin")
    end

    it "is not looked for where nothing could tell it: a verdict without the origin's hash stands, also under new rules" do
      prepared, first, = product_with(stored.fetch("excluded by the review"), hash: false)
      before = row_of(prepared, first).attributes.except("updated_at")
      first.reload.update!(original_url: first.original_url.sub("?", "-again?"))
      stub_const("Ai::ContentRules::VERSION", "#{Ai::ContentRules::VERSION}-next")
      model_says("approved")
      openai_requests.clear
      factory = workspaces

      prepare(prepared, workspaces: factory)

      expect(asked_for?(factory, first)).to be(false)
      expect(row_of(prepared, first).attributes.except("updated_at")).to eq(before)
    end
  end

  # The adapter stores the original rendition where a request confirmed
  # it, and the largest rendition of the page otherwise: one image, one
  # key, one row, and for a reading another address, other bytes and
  # another hash.
  describe "another rendition of the same image" do
    def at_renditions(verdict)
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      first = listing.images.first
      first.update_columns(original_url: "https://cdn.example.com/images/stencil/original/products/77/#{first.id}/statue__1.jpg?c=2", content_hash: "o")
      model_says(verdict)
      prepared = prepare(listing, workspaces: workspaces(origins: { first.id => %("o") })).prepared
      [ prepared, first, first.original_url ]
    end

    it "proves nothing: an exclusion for a sexualised minor stands, and the product stays excluded" do
      prepared, first, original = at_renditions(%w[excluded sexualised_minor])
      before = kept(row_of(prepared, first))
      expect(prepared.state).to eq("excluded")
      first.reload.update!(original_url: original.sub("/stencil/original/", "/stencil/1280x1280/"), content_hash: nil)
      model_says("approved")
      openai_requests.clear

      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: { first.id => "the rendition" }, origins: { first.id => %("r") }))

      expect(asked).not_to include("content_review")
      expect(kept(row_of(prepared, first))).to eq(before)
      expect(row_of(prepared, first)).to have_attributes(reviewed_url: original, origin_hash: "o")
      expect(PreparedProduct.find(prepared.id).state).to eq("excluded")
    end

    it "is a file nobody reviewed for an approved image: it is reviewed, and the original is the reviewed file again when the listing names it" do
      prepared, first, original = at_renditions("approved")
      rendition = original.sub("/stencil/original/", "/stencil/1280x1280/")
      first.reload.update!(original_url: rendition, content_hash: nil)
      model_says(%w[uncertain unclear_image])

      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: { first.id => "the rendition" }, origins: { first.id => %("r") }))

      expect(row_of(prepared, first)).to have_attributes(status: "manual_review", reasons: %w[unclear_image], sha256: sha("the rendition"), reviewed_url: rendition, origin_hash: "r")

      # The doubt is of the rendition's bytes; nothing proves the original to be another picture, so it stands.
      first.reload.update!(original_url: original, content_hash: "o")
      model_says("approved")
      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(origins: { first.id => %("o") }))

      expect(row_of(prepared, first)).to have_attributes(status: "manual_review", reasons: %w[unclear_image], sha256: sha("the rendition"))
    end
  end

  describe "new rules, a new prompt or another model" do
    def judged_again(verdict, answer)
      prepared, first, = product_with(verdict, hash: true)
      before = kept(row_of(prepared, first))
      stub_const("Ai::ContentRules::VERSION", "#{Ai::ContentRules::VERSION}-next")
      model_says(answer)
      openai_requests.clear
      prepare(prepared, force: %w[image_review])
      expect(asked).to include("content_review")
      [ prepared, row_of(prepared, first), before ]
    end

    stored.each do |verdict, was|
      # 0 approved, 1 a person decides, 2 a person can only leave it out, 3 left out, 4 the product with it
      had = { "approved" => 0, %w[uncertain unclear_image] => 1, %w[uncertain possible_minor] => 2, %w[excluded exposed_genitals] => 3, %w[excluded sexualised_minor] => 4 }
      # The file is the same: what counts is what the review found of it. A person's decision stays with the row.
      strictness = had.fetch(was[:answer])

      { "approved" => 0, %w[uncertain unclear_image] => 1, %w[uncertain possible_minor] => 2, %w[excluded exposed_genitals] => 3, %w[excluded sexualised_minor] => 4 }.each do |answer, now|
        if now < strictness
          it "#{verdict}: the model now says #{Array(answer).last}, which is less strict, and the verdict stands as it was" do
            prepared, row, before = judged_again(was, answer)

            expect(kept(row)).to eq(before)
            expect(prepared.reload.state).to eq("excluded") if was[:answer] == %w[excluded sexualised_minor]
          end
        else
          it "#{verdict}: the model now says #{Array(answer).last}, which is no less strict, and that is the verdict" do
            prepared, row, before = judged_again(was, answer)

            expect(row).to have_attributes(reviewed_status: answer == "approved" ? "approved" : answer.first == "excluded" ? "excluded" : "manual_review")
            expect(row.reasons).to eq(answer == "approved" ? [] : [ answer.last ])
            # The file is the same: the hash it was reviewed under, and a person's decision where the verdict still allows it.
            expect(row).to have_attributes(sha256: before["sha256"], origin_hash: "origin-#{row.product_image_id}")
            still = was[:decision] == "approved" && answer == %w[uncertain unclear_image]
            expect(row.decision).to eq(was[:decision] == "approved" && !still ? nil : was[:decision])
            expect(row.status == "approved").to be(still || (answer == "approved" && was[:decision] != "excluded"))
            expect(prepared.reload.state).to eq("excluded") if answer == %w[excluded sexualised_minor]
          end
        end
      end
    end

    it "do not have a file judged again that holds the image back and that nothing could tell from another" do
      prepared, first, = product_with(stored.fetch("possibly of a minor"), hash: false)
      before = kept(row_of(prepared, first))
      first.update_columns(sha256: sha("other bytes at the last download"))
      stub_const("Ai::ContentRules::VERSION", "#{Ai::ContentRules::VERSION}-next")
      model_says("approved")
      factory = workspaces

      prepare(prepared, workspaces: factory, force: %w[image_review])

      expect(asked_for?(factory, first)).to be(false)
      expect(kept(row_of(prepared, first))).to eq(before)
    end
  end

  describe "the same file twice in a gallery" do
    it "does not lend its new verdict to an image whose own verdict is stricter" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      one, two = listing.images.to_a
      same = { one.id => "one picture", two.id => "one picture" }
      model_says(%w[excluded exposed_genitals])
      prepared = prepare(listing, workspaces: workspaces(files: same)).prepared
      expect(prepared.images.reload.map(&:status)).to eq(%w[excluded excluded])
      # No review of the present versions has the file, and no answer is in the cache: it is judged again, once for both images.
      ImageReview.delete_all
      AiResult.delete_all
      model_says("approved")
      openai_requests.clear

      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: same), force: %w[image_review])

      expect(asked.count("content_review")).to eq(1)
      expect(prepared.images.reload.map(&:status)).to eq(%w[excluded excluded])
      expect(prepared.images.map(&:reasons)).to eq([ %w[exposed_genitals], %w[exposed_genitals] ])
    end

    {
      "excluded" => [ %w[excluded exposed_genitals], "excluded", %w[exposed_genitals] ],
      "possibly of a minor" => [ %w[uncertain possible_minor], "manual_review", %w[possible_minor] ]
    }.each do |name, (answer, status, reasons)|
      it "gives an image that is listed with the same bytes the strictest verdict the product has of them (#{name}), whatever new rules say" do
        listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
        one, two = listing.images.to_a
        model_says(answer)
        prepared = prepare(listing, workspaces: workspaces(files: { one.id => "one picture" })).prepared
        before = kept(row_of(prepared, one))
        three = create(:product_image, product: listing, position: 2)
        stub_const("Ai::ContentRules::VERSION", "#{Ai::ContentRules::VERSION}-next")
        model_says("approved")

        prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: { one.id => "one picture", three.id => "one picture" }))

        expect(kept(row_of(prepared, one))).to eq(before)
        expect(row_of(prepared, three)).to have_attributes(status: status, reviewed_status: status, reasons: reasons, sha256: sha("one picture"), decision: nil)
        expect(row_of(prepared, three).approval_refusal).to be_present
        # The verdict is that of the first image: no review of the present rules is this row's.
        expect(row_of(prepared, three).image_review).to be_nil
        expect(row_of(prepared, two)).to have_attributes(status: "approved")
      end
    end

    # Rows as the code before left them: one file, two verdicts.
    it "levels two verdicts of the same bytes at the next review, and takes no hash from a response that was not of the file" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      one, two = listing.images.to_a
      same = { one.id => "one picture", two.id => "one picture" }
      model_says(%w[excluded exposed_genitals])
      prepared = prepare(listing, workspaces: workspaces(files: same, origins: { one.id => %("o-1"), two.id => %("o-2") })).prepared
      row_of(prepared, two).update_columns(status: "manual_review", reviewed_status: "manual_review", reasons: %w[unclear_image])
      address = two.original_url
      # The second image is listed at another address, where other bytes arrive under another hash: nothing is proven.
      two.reload.update!(original_url: two.original_url.sub("?", "-again?"))
      model_says("approved")

      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: same.merge(two.id => "other bytes"), origins: { one.id => %("o-1"), two.id => %("x") }))

      expect(row_of(prepared, two)).to have_attributes(
        status: "excluded", reviewed_status: "excluded", reasons: %w[exposed_genitals], sha256: sha("one picture"), origin_hash: "o-2", reviewed_url: address
      )
      expect(row_of(prepared, one)).to have_attributes(status: "excluded", origin_hash: "o-1")
    end

    it "does not pass on a person's decision: it is about one image of the gallery" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      one, = listing.images.to_a
      model_says("approved")
      prepared = prepare(listing, workspaces: workspaces(files: { one.id => "one picture" })).prepared
      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row_of(prepared, one), "excluded")
      three = create(:product_image, product: listing, position: 2)

      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: { one.id => "one picture", three.id => "one picture" }))

      expect(row_of(prepared, one)).to have_attributes(status: "excluded", decision: "excluded")
      expect(row_of(prepared, three)).to have_attributes(status: "approved", decision: nil)
    end

    it "does not pass on a person's approval either: the image listed again has what the review found of the file" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      one, = listing.images.to_a
      model_says(%w[uncertain unclear_image])
      prepared = prepare(listing, workspaces: workspaces(files: { one.id => "one picture" })).prepared
      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row_of(prepared, one), "approved")
      three = create(:product_image, product: listing, position: 2)
      stub_const("Ai::ContentRules::VERSION", "#{Ai::ContentRules::VERSION}-next")
      model_says("approved")

      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: { one.id => "one picture", three.id => "one picture" }))

      expect(row_of(prepared, one)).to have_attributes(status: "approved", decision: "approved", reviewed_status: "manual_review")
      expect(row_of(prepared, three)).to have_attributes(status: "manual_review", reviewed_status: "manual_review", reasons: %w[unclear_image], decision: nil)
    end

    # Rows as the code before left them: one file, three images, and of them a doubt, an approval and a person's exclusion.
    it "takes the strictest of what the review found of the bytes, not of what a person decided about one image" do
      listing = supplier_listing(supplier: supplier, images: 3, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      one, two, three = listing.images.to_a
      same = [ one, two, three ].to_h { |image| [ image.id, "one picture" ] }
      model_says("approved")
      prepared = prepare(listing, workspaces: workspaces(files: same)).prepared
      row_of(prepared, two).update_columns(status: "manual_review", reviewed_status: "manual_review", reasons: %w[unclear_image])
      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row_of(prepared, one), "excluded")
      four = create(:product_image, product: listing, position: 3)

      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: same.merge(four.id => "one picture")))

      expect(row_of(prepared, four)).to have_attributes(status: "manual_review", reasons: %w[unclear_image], decision: nil)
      expect(row_of(prepared, three)).to have_attributes(status: "manual_review", reasons: %w[unclear_image])
      expect(row_of(prepared, one)).to have_attributes(status: "excluded", decision: "excluded", reviewed_status: "manual_review")
    end
  end

  # An image that is held back is not looked at while its file changes, so
  # a decision that lets it go is about a file that may be gone.
  describe "a person's decision after the file changed" do
    let(:listing) { supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio") }
    let(:image) { listing.images.first }

    def decide(prepared, decision) = Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row_of(prepared, image), decision)
    def due(prepared) = Imports::Pipeline.new(PreparedProduct.find(prepared.id)).due_for_creation
    def run(prepared, **options) = prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(**options))

    before do
      store_shop_values(editions: %w[Regular])
      image.update_columns(content_hash: "h1")
    end

    {
      "an exclusion taken back" => { answer: "approved", first: "excluded", then: nil },
      "an undecided image approved" => { answer: %w[uncertain unclear_image], first: nil, then: "approved" }
    }.each do |name, history|
      { "another hash" => { content_hash: "h2" }, "another address" => { original_url: "https://cdn.example.com/images/new.jpg" } }.each do |what, change|
        it "makes the review due for #{name} where the listing states #{what}, creates nothing until then, and the new file is judged" do
          model_says(history[:answer])
          prepared = run(Imports::Intake.call(listing)).prepared
          decide(prepared, history[:first]) if history[:first]
          ProductImage.find(image.id).update!(change)
          run(prepared, files: { image.id => "a new picture" })
          expect(row_of(prepared, image).status).not_to eq("approved")

          decide(prepared, history[:then])

          expect(row_of(prepared, image).status).to eq("approved")
          expect(due(prepared)).to eq("image_review")
          expect(prepared.decisions.order(:id).last.details).to include("review_again" => true)

          model_says(%w[excluded sexualised_minor])
          run(prepared, files: { image.id => "a new picture" })

          expect(row_of(prepared, image)).to have_attributes(status: "excluded", reasons: %w[sexualised_minor], sha256: sha("a new picture"), decision: nil)
          expect(PreparedProduct.find(prepared.id).state).to eq("excluded")
        end
      end

      it "asks for no review again for #{name} where nothing says that the file changed" do
        model_says(history[:answer])
        prepared = run(Imports::Intake.call(listing)).prepared
        decide(prepared, history[:first]) if history[:first]

        decide(prepared, history[:then])

        expect(row_of(prepared, image).status).to eq("approved")
        expect(due(prepared)).to be_nil
        expect(prepared.decisions.order(:id).last.details).not_to have_key("review_again")
      end
    end

    it "asks for no review again where the image is left out, whatever the listing says" do
      model_says("approved")
      prepared = run(Imports::Intake.call(listing)).prepared
      before = prepared.steps.find_by!(name: "image_review").input_fingerprint
      ProductImage.find(image.id).update!(content_hash: "h2")

      decide(prepared, "excluded")

      expect(prepared.steps.find_by!(name: "image_review").input_fingerprint).to eq(before)
    end
  end

  # The hash of the origin speaks of the file at one address.
  it "proves nothing by a hash that was stated at another address, where the reviewed file was seen at this one without a hash" do
    listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
    image = listing.images.first
    image.update_columns(content_hash: "ha")
    model_says(%w[excluded sexualised_minor])
    prepared = prepare(listing, workspaces: workspaces(files: { image.id => "one picture" }, origins: { image.id => %("ha") })).prepared
    ProductImage.find(image.id).update!(original_url: "https://cdn.example.com/images/moved.jpg")
    prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: { image.id => "one picture" }))
    expect(row_of(prepared, image)).to have_attributes(reviewed_url: "https://cdn.example.com/images/moved.jpg", origin_hash: nil)

    model_says("approved")
    ProductImage.find(image.id).update!(content_hash: "hc")
    prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: { image.id => "the same, compressed again" }, origins: { image.id => %("hc") }))

    expect(row_of(prepared, image)).to have_attributes(status: "excluded", reasons: %w[sexualised_minor], sha256: sha("one picture"))
  end

  # A reason that excludes the product does so in whatever status its image is.
  describe "a reason that excludes the product" do
    def judged_again(first, second, decision: nil, files: {}, **listed)
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      image = listing.images.first
      model_says(first)
      prepared = prepare(listing, workspaces: workspaces).prepared
      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row_of(prepared, image), decision) if decision
      ProductImage.find(image.id).update!(listed) if listed.any?
      stub_const("Ai::ContentRules::VERSION", "#{Ai::ContentRules::VERSION}-next")
      model_says(second)
      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: files.transform_keys { image.id }), force: %w[image_review])
      [ PreparedProduct.find(prepared.id), row_of(prepared, image) ]
    end

    {
      [ %w[uncertain sexualised_minor], %w[excluded exposed_genitals] ] => [ "excluded", %w[exposed_genitals sexualised_minor] ],
      [ %w[uncertain tentacle_sexual_act], %w[excluded exposed_genitals] ] => [ "excluded", %w[exposed_genitals tentacle_sexual_act] ],
      [ %w[uncertain explicit_sexual_act], %w[uncertain unclear_image] ] => [ "manual_review", %w[unclear_image explicit_sexual_act] ],
      [ %w[uncertain explicit_sexual_act], "approved" ] => [ "manual_review", %w[explicit_sexual_act] ],
      # And the other way round: a doubt of the new rules that excludes the product is not lost behind a stricter verdict.
      [ %w[excluded exposed_genitals], %w[uncertain sexualised_minor] ] => [ "excluded", %w[exposed_genitals sexualised_minor] ]
    }.each do |(first, second), (status, reasons)|
      it "stays with the image (#{Array(first).join(' ')}, then #{Array(second).join(' ')})" do
        prepared, row = judged_again(first, second)

        expect(row).to have_attributes(status: status, reviewed_status: status)
        expect(row.reasons).to match_array(reasons)
        expect(prepared.state).to eq("excluded")
      end
    end

    it "stays where a person approved the image and another file arrives that nothing proves to be another picture" do
      prepared, row = judged_again(%w[uncertain explicit_sexual_act], "approved", decision: "approved", files: { image: "other bytes" }, original_url: "https://cdn.example.com/images/moved.jpg")

      expect(row).to have_attributes(status: "manual_review", reasons: %w[explicit_sexual_act], sha256: sha("other bytes"), decision: nil)
      expect(prepared.state).to eq("excluded")
    end

    it "goes to every image with these bytes, also from one whose verdict is not the strictest" do
      listing = supplier_listing(supplier: supplier, images: 3, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      one, two, three = listing.images.to_a
      same = [ one, two, three ].to_h { |image| [ image.id, "one picture" ] }
      model_says("approved")
      prepared = prepare(listing, workspaces: workspaces(files: same)).prepared
      row_of(prepared, one).update_columns(status: "excluded", reviewed_status: "excluded", reasons: %w[exposed_genitals])
      row_of(prepared, two).update_columns(status: "manual_review", reviewed_status: "manual_review", reasons: %w[explicit_sexual_act])

      prepare(PreparedProduct.find(prepared.id), workspaces: workspaces(files: same), force: %w[image_review])

      rows = [ one, two, three ].map { |image| row_of(prepared, image) }
      expect(rows.map(&:status)).to eq(%w[excluded excluded excluded])
      expect(rows.map(&:reasons)).to all(match_array(%w[exposed_genitals explicit_sexual_act]))
      expect(PreparedProduct.find(prepared.id).state).to eq("excluded")
    end
  end
end
