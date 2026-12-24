module Ai
  module Tasks
    # The English description of a product. The model writes; whether the
    # text has the required length is counted here, against the numbers of
    # the wording the instructions were made of, and whether it names a
    # money amount is looked for here (Ai::MoneyAmounts), whatever the
    # rules of the wording say.
    #
    # Where the wording says so, the model is shown the product's photos
    # after the product block: those the analysis is shown (Ai::Photos),
    # approved images only. A file is fetched only when the question was
    # not answered before.
    class WriteCopy
      # wording: the one the request was made of. photos: how many were
      # shown. money_amounts: [[where, amount], ...]; empty without a text.
      Result = Data.define(:copy, :word_count, :refusal, :cached, :wording, :photos, :money_amounts) do
        def refused? = !refusal.nil?
        def within_length? = !word_count.nil? && wording.words.cover?(word_count)
      end

      # wording and model: those in use unless given; a person may have saved
      # both (DescriptionInstruction), and they are read together. The model
      # in use is AI_CONTENT_MODEL unless one was chosen on the page.
      # workspace: where the photos are fetched from (Images::Workspace),
      # for a wording that sends them.
      def initialize(client:, model: nil, wording: nil, workspace: nil)
        in_use = DescriptionInstruction.in_use if model.nil? || wording.nil?
        @client = client
        @model = model || in_use.model
        @wording = wording || in_use.wording
        @workspace = workspace
      end

      # analysis: the output of Ai::Tasks::AnalyzeProduct. description: the
      # lines of the supplier's description code kept
      # (Imports::ListingDescription#long_lines); none where it kept none, and the
      # text is then written from the rest of the data. material: the
      # product's material, the one its title names; it is sent only where
      # the wording says so. verdicts: the gallery as the content review
      # left it (Ai::Tasks::ReviewGallery::Verdict, in gallery order); its
      # approved images are the photos, shown only where the wording says so.
      def call(product, analysis:, description:, material: nil, verdicts: [])
        photos = @wording.photos_in_data ? Photos.parts(verdicts, workspace: @workspace) : []
        # Without a photo to show, the text alone is sent, as the wording
        # without photos sends it: no sentence about photos, and the version
        # and the cache key of that wording.
        wording = photos.empty? ? @wording.with(photos_in_data: false) : @wording
        request = Prompts::ProductCopy.request(product, facts: facts(product, analysis, material), description: description, model: @model, wording: wording, photos: photos)
        result = @client.call(request, product: product)
        if result.refused?
          return Result.new(copy: nil, word_count: nil, refusal: result.refusal, cached: result.cached?, wording: wording, photos: photos.size, money_amounts: [])
        end

        copy = {
          "heading" => result.output["heading"].to_s.squish,
          "paragraph" => result.output["paragraph"].to_s.squish,
          "features" => Array(result.output["features"]).filter_map { |feature| feature.to_s.squish.presence }.first(wording.max_features)
        }
        Result.new(
          copy: copy, word_count: copy["paragraph"].split.size, refusal: nil, cached: result.cached?, wording: wording, photos: photos.size,
          money_amounts: MoneyAmounts.in_copy(copy)
        )
      end

      private

      # Names the model was not sure of are not written about. The labels and
      # their order are Prompts::ProductCopy.data_labels.
      def facts(product, analysis, material)
        sure = ->(confidence) { confidence != "low" }
        {
          "Franchise" => (analysis["franchise"] if sure.call(analysis["franchise_confidence"])),
          "Characters" => Array(analysis["characters"]).select { |character| sure.call(character["confidence"]) }.map { |character| character["name"] },
          "Studio" => product.studio,
          **(@wording.material_in_data ? { "Material" => material } : {}),
          "What the photos show" => analysis["visual_summary"],
          "Features" => Array(analysis["features"])
        }
      end
    end
  end
end
