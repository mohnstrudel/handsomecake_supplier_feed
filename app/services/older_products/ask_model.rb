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
  #      approved is noted, so that no page shows it (HeldBackPicture).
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
    # It answered, and with no picture: a web page, a redirect to nowhere.
    class NoPicture < StandardError; end

    def initialize(run, supplier, workspaces: Images::Workspace, pictures: Images::ComparedPictures.new(supplier))
      @run = run
      @supplier = supplier
      @workspaces = workspaces
      @pictures = pictures
    end

    # product: ModelQuestions::Product. Raises one of the above, one of
    # Images::SmallFile::REFUSALS, or an Ai::Error.
    def about(product)
      @workspaces.open(nil, download: @pictures) do |workspace|
        verdicts = reviewed(product, workspace)
        shop = shown(product.questions.first.product_pictures.map { |url| verdicts["shop", url] })
        product.questions.each { |question| ask(question, shop, shown([ verdicts["listing", question.card_picture] ]), workspace) }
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
    def reviewed(product, workspace)
      wanted = [ *product.questions.first.product_pictures.map { |url| [ "shop", url ] }, *product.questions.map { |question| [ "listing", question.card_picture ] } ].uniq
      had = wanted.map { |side, url| Images::ComparedPictures::Picture.new(side: side, original_url: url) }.select { |picture| fetched?(picture, workspace) }
      found = had.empty? ? [] : Ai::Tasks::ReviewGallery.new(client: self, workspace: workspace).call(nil, images: had).verdicts
      HeldBackPicture.note!(found.to_h { |verdict| [ verdict.image.original_url, verdict.status ] })
      by_place = found.index_by { |verdict| [ verdict.image.side, verdict.image.original_url ] }
      ->(side, url) { by_place[[ side, url ]] }
    end

    def fetched?(picture, workspace)
      workspace.fetch(picture).present?
    rescue *Images::SmallFile::REFUSALS
      raise
    rescue Http::Error, Images::Error => e
      # A file that is gone, is none or is damaged is an answer: the product goes on with its other pictures.
      return false unless Images::SmallFile.unanswered?(e)

      raise (e.is_a?(Http::RequestFailedError) || e.try(:status).to_i >= 500 ? Unanswered : NoPicture), e.class.name
    end

    # The pictures of a side that may be shown, :held_back or :unavailable.
    def shown(verdicts)
      verdicts = verdicts.compact
      return :unavailable if verdicts.empty?
      return :held_back if verdicts.any? { |verdict| verdict.reasons.intersect?(Ai::ContentRules::PRODUCT_EXCLUSIONS) }

      verdicts.select(&:approved?).presence || :held_back
    end

    def ask(question, shop, listing, workspace)
      side = [ shop, listing ].find { |one| one.is_a?(Symbol) }
      return keep(question, result: side.to_s) if side

      answer = Ai::Tasks::CompareStatue.new(client: self, workspace: workspace).call(shop: [ question.product_title, shop ], listing: [ question.card_title, listing.first ])
      keep(question, **answer.to_h, shown_pictures: shop.map { |verdict| verdict.image.original_url })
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
