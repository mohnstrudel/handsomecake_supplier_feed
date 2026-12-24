require "rails_helper"

# What a run of the content review may do to a verdict the product has of an
# image (#120; docs/AI.md, "A verdict that stands"). The supplier's CDN
# delivers other bytes of the same picture, a model answers twice in two
# ways, and a download fails now and then. None of that may undo what a
# review or a person found: a verdict is replaced only by one that is as
# strict or stricter, unless the picture is proven to be another (both
# hashes of the origin known and different, or another address).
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
  # What the next run finds of the image. proof: the picture is proven to be
  # another; same: the file is the reviewed one. needs_hash: only where the
  # verdict keeps the origin's hash.
  found = {
    "the download fails" => {},
    "the file cannot be read" => {},
    "the same bytes arrive" => { same: true },
    "other bytes arrive and the origin states the hash it stated for the reviewed file" => { same: true, needs_hash: true },
    "other bytes arrive and the response states no hash" => {},
    "other bytes arrive and the origin states another hash" => { proof: true, needs_hash: true },
    "the image is at another address" => { proof: true }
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
  def product_with(stored, hash:)
    @count = @count.to_i + 1
    listing = supplier_listing(
      supplier: supplier, images: 2, external_id: "standing-#{@count}", original_title: "Elden Ring Messmer the Impaler #{@count} 1/6 Scale Statue",
      franchise: "Elden Ring", character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6"
    )
    first, second = listing.images.to_a
    model_says(stored.fetch(:answer))
    prepared = prepare(listing, workspaces: workspaces(origins: { second.id => %("origin-#{second.id}") }.merge(hash ? { first.id => %("origin-#{first.id}") } : {}))).prepared
    row = prepared.images.reload.detect { |image| image.product_image_id == first.id }
    if stored[:decision]
      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row, stored[:decision])
      prepare(PreparedProduct.find(prepared.id))
    end
    [ PreparedProduct.find(prepared.id), first, second ]
  end

  # The workspace of the next run, after the supplier's side changed as the example says.
  def next_run(what, first, second)
    stated = { second.id => %("origin-#{second.id}") }
    other = "the picture of image #{first.id}, in other bytes"
    # A later download delivered other bytes of the image: only then is a file that is held back asked for at all.
    first.update_columns(sha256: sha("a download in between"), sha256_at: Time.current)
    case what
    when "the download fails" then workspaces(origins: stated, failures: { first.id => Http::RequestFailedError.new("timeout", url: first.original_url) })
    when "the file cannot be read" then workspaces(origins: stated, unreadable: [ first.id ])
    when "the same bytes arrive" then workspaces(origins: stated.merge(first.id => %("origin-#{first.id}")))
    when /states the hash it stated/ then workspaces(origins: stated.merge(first.id => %(W/"origin-#{first.id}")), files: { first.id => other })
    when /states no hash/ then workspaces(origins: stated, files: { first.id => other })
    when /states another hash/ then workspaces(origins: stated.merge(first.id => %("another-origin")), files: { first.id => other })
    when "the image is at another address"
      first.update_columns(original_url: first.original_url.sub("?", "-again?"), sha256: nil, sha256_at: nil)
      workspaces(origins: stated, files: { first.id => other })
    end
  end

  def row_of(prepared, image) = prepared.images.reload.detect { |row| row.product_image_id == image.id }
  def kept(row) = row.attributes.except("updated_at", "position", "visual_hash")
  # The stand-in notes a file as downloaded once it delivered it.
  def asked_for?(factory, image) = factory.opened.last.downloads.include?(image.id)
  def notes(prepared) = codes(prepared.steps.find_by!(name: "image_review").reasons("notes"))

  [ true, false ].each do |hash|
    describe hash ? "that keeps the hash the origin stated for the reviewed file" : "that keeps no hash of the origin" do
      stored.each do |verdict, was|
        found.each do |what, finding|
          proven = finding[:proof] && (hash || !finding[:needs_hash])
          same = finding[:same] && (hash || !finding[:needs_hash])
          fetched = !%w[fails read].any? { |word| what.include?(word) }
          replaced = fetched && (proven || (!was[:held_back] && !same))

          if replaced
            it "#{verdict}: #{what}, so it is reviewed as #{proven ? 'another picture' : 'a file nobody reviewed'}, and the model's answer counts" do
              answers.each do |name, (answer, status, reasons)|
                prepared, first, second = product_with(was, hash: hash)
                factory = next_run(what, first, second)
                model_says(answer)
                openai_requests.clear

                prepare(prepared, workspaces: factory, force: %w[image_review])

                row = row_of(prepared, first)
                expect(asked).to include("content_review"), name
                expect(row).to have_attributes(reviewed_status: status, status: status, reasons: reasons, decision: nil, decided_by: nil), name
                expect(row.sha256).to eq(sha("the picture of image #{first.id}, in other bytes")), name
                expect(row.reviewed_url).to eq(first.reload.original_url), name
                expect(prepared.reload.state).to eq("excluded"), name if status == "excluded"
                expect(row_of(prepared, second)).to have_attributes(status: "approved", origin_hash: "origin-#{second.id}"), name
              end
            end
          else
            it "#{verdict}: #{what}, and the verdict stands as it was, whatever the model would say now" do
              prepared, first, second = product_with(was, hash: hash)
              before = kept(row_of(prepared, first))
              state = prepared.state
              factory = next_run(what, first, second)
              model_says("approved")
              openai_requests.clear

              prepare(prepared, workspaces: factory, force: %w[image_review])

              expect(asked).not_to include("content_review")
              # The approved file as it was reviewed, delivered again: the verdict now names the hash its origin states.
              named = !was[:held_back] && !hash && what == "the same bytes arrive"
              expect(kept(row_of(prepared, first))).to eq(named ? before.merge("origin_hash" => "origin-#{first.id}") : before)
              expect(prepared.reload.state).to eq(state)
              expect(prepared.reload.state).to eq("excluded") if was[:answer] == %w[excluded sexualised_minor]
              expect(row_of(prepared, first).approval_refusal).to be_present if was[:held_back] && was[:answer] != %w[uncertain unclear_image]
              # A file that holds the image back is asked for only where its answer could prove another picture.
              wanted = !was[:held_back] || hash
              expect(asked_for?(factory, first)).to be(wanted) if fetched
              expect(notes(prepared).include?("images_not_fetched")).to be(!fetched && wanted)
              # The step counts what the review found, as before: a person's decision is not the review's exclusion.
              expect(notes(prepared).include?("images_excluded")).to be(Array(was[:answer]).first == "excluded")
            end
          end
        end
      end
    end
  end

  describe "what is no verdict of a picture" do
    it "is an image no file could be had of: it is reviewed once its file can be fetched, like a new one" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      first = listing.images.first
      model_says("approved")
      prepared = prepare(listing, workspaces: workspaces(failures: { first.id => Http::RequestFailedError.new("timeout", url: first.original_url) })).prepared
      expect(row_of(prepared, first)).to have_attributes(status: "manual_review", reasons: %w[download_failed])

      prepare(prepared.reload, force: %w[image_review])

      expect(row_of(prepared, first)).to have_attributes(status: "approved", reasons: [], sha256: sha("bytes of image #{first.id}"))
    end

    it "is such an image also where an earlier download left its hash on the listing's row" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      first = listing.images.first
      first.update_columns(sha256: sha("bytes of image #{first.id}"), sha256_at: Time.current)
      model_says("approved")
      prepared = prepare(listing, workspaces: workspaces(failures: { first.id => Http::RequestFailedError.new("timeout", url: first.original_url) })).prepared
      expect(row_of(prepared, first)).to have_attributes(status: "manual_review", reasons: %w[download_failed], sha256: first.sha256)

      prepare(prepared.reload, force: %w[image_review])

      expect(row_of(prepared, first)).to have_attributes(status: "approved", reasons: [])
    end

    it "except where a person left that image out: their word stands until the image is at another address" do
      listing = supplier_listing(supplier: supplier, images: 2, original_title: "Elden Ring Messmer Statue", studio: "Dragon Studio")
      first = listing.images.first
      model_says("approved")
      prepared = prepare(listing, workspaces: workspaces(failures: { first.id => Http::RequestFailedError.new("timeout", url: first.original_url) })).prepared
      Imports::Decisions.new(PreparedProduct.find(prepared.id), by: admin).decide_image(row_of(prepared, first), "excluded")
      before = kept(row_of(prepared, first))

      prepare(PreparedProduct.find(prepared.id), force: %w[image_review])
      expect(kept(row_of(prepared, first))).to eq(before)

      first.update_columns(original_url: first.original_url.sub("?", "-again?"))
      prepare(PreparedProduct.find(prepared.id))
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

  describe "a picture proven to be another" do
    it "keeps the verdict the product has while its file cannot be fetched: a failed download is no finding" do
      prepared, first, = product_with(stored.fetch("possibly of a minor"), hash: true)
      before = kept(row_of(prepared, first))
      first.update_columns(original_url: first.original_url.sub("?", "-again?"), sha256: nil)
      model_says("approved")

      prepare(prepared, workspaces: workspaces(failures: { first.id => Http::RequestFailedError.new("timeout", url: first.original_url) }))

      expect(kept(row_of(prepared, first))).to eq(before)
      expect(row_of(prepared, first).approval_refusal).to include("minor")
      expect(notes(prepared)).to include("images_not_fetched")
    end

    it "is the same picture after all where the new address delivers the reviewed bytes: the review of that file holds" do
      prepared, first, = product_with(stored.fetch("excluded by the review"), hash: false)
      first.update_columns(original_url: first.original_url.sub("?", "-again?"), sha256: nil)
      model_says("approved")
      openai_requests.clear

      prepare(prepared)

      expect(asked).not_to include("content_review")
      expect(row_of(prepared, first)).to have_attributes(status: "excluded", reasons: %w[exposed_genitals], reviewed_url: first.original_url)
    end
  end

  # The step's input names no version: new rules reach a product when its
  # review runs for another reason. Then the reviewed file is judged again,
  # and the verdict is the stricter of the two.
  describe "the reviewed file at another address" do
    it "is no other picture: new rules that would approve it do not lift its exclusion" do
      prepared, first, = product_with(stored.fetch("excluded for a sexualised minor, and the product with it"), hash: false)
      before = kept(row_of(prepared, first))
      first.update_columns(original_url: first.original_url.sub("?", "-again?"), sha256: nil)
      stub_const("Ai::ContentRules::VERSION", "#{Ai::ContentRules::VERSION}-next")
      model_says("approved")

      prepare(prepared)

      expect(asked).to include("content_review")
      expect(kept(row_of(prepared, first))).to eq(before)
      expect(prepared.reload.state).to eq("excluded")
    end

    it "is no other picture where the origin states the hash it stated for the reviewed file, whatever the bytes" do
      prepared, first, = product_with(stored.fetch("left out by a person"), hash: true)
      before = kept(row_of(prepared, first))
      first.update_columns(original_url: first.original_url.sub("?", "-again?"), sha256: nil)
      model_says("approved")
      openai_requests.clear

      prepare(prepared, workspaces: workspaces(files: { first.id => "other bytes" }, origins: { first.id => %(W/"origin-#{first.id}") }))

      expect(asked).not_to include("content_review")
      expect(kept(row_of(prepared, first)).except("reviewed_url")).to eq(before.except("reviewed_url"))
      expect(row_of(prepared, first)).to have_attributes(decision: "excluded", reviewed_url: first.original_url)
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
            expect(row).to have_attributes(sha256: before["sha256"], origin_hash: before["origin_hash"])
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
  end
end
