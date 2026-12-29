module OlderProducts
  # Asks a model about one product of the shop and the listings beside it,
  # within a run a person started (ModelComparisonRun; #165; docs/AI.md, "The
  # statue comparison"). ModelComparisonJob calls it and nothing else does.
  #
  #   1. The pictures of the questions are fetched, each once, from the
  #      stored addresses, for as long as the block of the workspace runs.
  #   2. The content review looks at those no review knows
  #      (Ai::Tasks::ReviewGallery). Only an approved picture is shown on.
  #      A side with a picture that excludes a whole product is not shown at
  #      all, nor is a side of which none is approved: held_back. What was not
  #      approved is noted, so that no page shows it (HeldBackPicture),
  #      whatever ends the work on the product.
  #   3. One question per pair (Ai::Tasks::CompareStatue), each answer
  #      written at once (ModelComparison).
  #
  # Every call to the model, the review's as well, goes through #call: before
  # each one the run is still open, model work still on, and the ceiling of
  # all runs and the budgets have room for the most it can cost.
  class AskModel
    # The run was closed meanwhile: nothing more is asked or written.
    class Closed < StandardError; end
    # Model work was switched off meanwhile.
    class SwitchedOff < StandardError; end
    # A picture server did not answer, or with an error of its own: another time.
    class Unanswered < StandardError; end
    # A picture server sent web pages in place of pictures for PAGES_IN_A_ROW products in a row, and no picture: it is no answer about a picture.
    class PagesOnly < StandardError; end

    PAGES_IN_A_ROW = 5

    def initialize(run, supplier, workspaces: Images::Workspace, pictures: Images::ComparedPictures.new(supplier))
      @run = run
      @supplier = supplier
      @workspaces = workspaces
      @pictures = pictures
      # { a side => the questions that wait for a picture of its server }
      @waiting = Hash.new { |waiting, side| waiting[side] = [] }
    end

    # product: ModelQuestions::Product. Whether each question has its row now:
    # one whose picture is a web page has it once that server sent a picture
    # (#pages). Raises one of the above, one of Images::SmallFile::REFUSALS, or
    # an Ai::Error.
    def about(product)
      @workspaces.open(nil, download: @pictures) do |workspace|
        verdicts, paged = reviewed(product, workspace)
        shop = shown(product.questions.first.product_pictures.map { |url| verdicts["shop", url] })
        product.questions.map { |question| ask(question, shop, shown([ verdicts["listing", question.card_picture] ]), paged, workspace) }.all?
      end
    end

    # As Ai::Client#call, for the tasks: one call, sent once, within what is left now.
    def call(request, product: nil)
      raise Closed unless @run.alive!
      raise SwitchedOff unless FeedSettings.import_ai_enabled?

      Ai::Client.new(run_key: ModelComparisonRun::KEY, run_limit: ModelComparisonRun.limit, max_retries: 0).call(request, product: product)
    end

    private

    # What the review says of each picture that could be had: verdicts[side, address], or nil.
    # And the sides a page stands for a picture on: { side => addresses }.
    def reviewed(product, workspace)
      wanted = [ *product.questions.first.product_pictures.map { |url| [ "shop", url ] }, *product.questions.map { |question| [ "listing", question.card_picture ] } ].uniq
                 .map { |side, url| Images::ComparedPictures::Picture.new(side: side, original_url: url) }
      came = wanted.group_by { |picture| fetched(picture, workspace) }
      had = came.fetch(:picture, [])
      paged = came.fetch(:page, []).group_by(&:side).transform_values { |pictures| pictures.map(&:original_url) }
      pages(product, had.map(&:side).uniq, paged.keys)
      found = had.empty? ? [] : Ai::Tasks::ReviewGallery.new(client: self, workspace: workspace).call(nil, images: had).verdicts
      by_place = found.index_by { |verdict| [ verdict.image.side, verdict.image.original_url ] }
      [ ->(side, url) { by_place[[ side, url ]] }, paged ]
    ensure
      note_held_back(wanted, workspace)
    end

    # From what is recorded of each file, not from what the review returned: an
    # error, a person's stop or the ceiling may end it after it saw some of them.
    def note_held_back(pictures, workspace)
      files = Array(pictures).filter_map { |picture| workspace.fetched(picture) }
      found = Ai::Tasks::ReviewGallery.reviews.where(sha256: files.map(&:sha256)).pluck(:sha256, :status).to_h
      HeldBackPicture.note!(files.select { |file| found.key?(file.sha256) }.to_h { |file| [ file.image.original_url, found[file.sha256] ] })
    end

    # :picture, :page, or nil for a file that is gone, is none or is damaged: the product goes on with its other pictures.
    def fetched(picture, workspace)
      :picture if workspace.fetch(picture)
    rescue *Images::SmallFile::REFUSALS
      raise
    rescue Http::Error, Images::Error => e
      next_time = e.is_a?(Http::RequestFailedError) || e.try(:status).to_i >= 500
      raise Unanswered, e.class.name if next_time && Images::SmallFile.unanswered?(e)

      :page if Images::SmallFile.unanswered?(e)
    end

    # What a page says depends on its server. Where that one sends pictures, the
    # page is about this address: the question can never be asked, and gets its
    # row (unavailable), as do those that waited to know. Where it sent no
    # picture for several products in a row, it says nothing about any of them.
    def pages(product, sent, paged)
      sent.each do |side|
        @run.met!(ModelComparisonRun::PAGES.fetch(side))
        waited = @waiting.delete(side).to_a.each { |question| keep(question, result: "unavailable") }
        waited.map(&:shopify_product_id).uniq.each { |id| @run.answered!(id) }
      end
      @sent = sent
      return unless (paged - sent).map { |side| @run.missed!(ModelComparisonRun::PAGES.fetch(side)) }.any? { |times| times >= PAGES_IN_A_ROW }

      @run.failed!(product.id, "picture")
      raise PagesOnly
    end

    # The pictures of a side that may be shown, :held_back or :unavailable.
    def shown(verdicts)
      verdicts = verdicts.compact
      return :unavailable if verdicts.empty?
      return :held_back if verdicts.any? { |verdict| verdict.reasons.intersect?(Ai::ContentRules::PRODUCT_EXCLUSIONS) }

      verdicts.select(&:approved?).presence || :held_back
    end

    # Whether the question has its row: false where it waits (#pages).
    def ask(question, shop, listing, paged, workspace)
      side = [ shop, listing ].find { |one| one.is_a?(Symbol) }
      if side == :unavailable && (server = waits_for(question, shop, paged))
        @waiting[server] << question
        return false
      end
      return keep(question, result: side.to_s) if side

      answer = Ai::Tasks::CompareStatue.new(client: self, workspace: workspace).call(shop: [ question.product_title, shop ], listing: [ question.card_title, listing.first ])
      keep(question, **answer.to_h, shown_pictures: shop.map { |verdict| verdict.image.original_url })
    end

    # The side whose server sent a page for the picture the question lacks, and no picture for this product; or nil.
    def waits_for(question, shop, paged)
      server, addresses = shop == :unavailable ? [ "shop", question.product_pictures ] : [ "listing", [ question.card_picture ] ]
      server if @sent.exclude?(server) && paged.fetch(server, []).intersect?(addresses)
    end

    # Only while the run is open: one that was stopped writes nothing more.
    def keep(question, **answer)
      raise Closed unless @run.alive!

      ModelComparison.create_or_find_by!(asked_digest: question.digest) do |row|
        row.assign_attributes(
          model_comparison_run: @run, supplier: @supplier, **question.to_h, **answer,
          model: Ai::Tasks::CompareStatue::MODEL, prompt_version: Ai::Prompts::StatueComparison::VERSION, rules_version: Ai::ContentRules::VERSION
        )
      end
    end
  end
end
