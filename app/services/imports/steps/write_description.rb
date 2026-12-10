module Imports
  module Steps
    # The English description (Ai::Tasks::WriteCopy), written from the names
    # as they were prepared and from what the analysis saw. The franchise is
    # given with its full title, so that the text keeps it where the title
    # of the product uses a short form.
    class WriteDescription < Base
      step "copy"
      requires "identity"

      def input
        {
          "facts" => facts, "title" => product.original_title,
          "description" => product.description.to_s.squish.truncate(Ai::Prompts::ProductAnalysis::DESCRIPTION_LIMIT),
          "studio" => product.studio, "locked" => prepared.locked?("copy")
        }
      end

      def call
        return outcome(details: { "locked" => true }) if prepared.locked?("copy")
        # Without an analysis nobody has seen the product: nothing is written about it.
        return store(nil, details: { "written" => false }) if prepared.analysis.blank?

        context.require_model!
        result = Ai::Tasks::WriteCopy.new(client: context.client).call(product, analysis: facts)
        # Which instructions were refused matters as much as which were answered.
        refused = { "written" => false, "instructions" => result.wording.version }
        return store(nil, details: refused, review: [ reason("copy_refused", result.refusal.to_s.truncate(200)) ]) if result.refused?

        # The length the instructions asked for, not one the model claims.
        words = result.wording.words
        review = result.within_length? ? [] : [ reason("copy_length", "The paragraph has #{result.word_count} words; #{words.min} to #{words.max} are wanted.") ]
        store(result.copy, details: { "written" => true, "words" => result.word_count, "instructions" => result.wording.version }, review: review)
      end

      private

      def store(copy, **parts)
        prepared.prepare("model", copy: copy)
        prepared.save!
        outcome(**parts)
      end

      # The analysis with the names as they stand now, a person's correction included.
      def facts
        franchise = prepared.franchise
        named = franchise && (franchise.full_name == franchise.name ? franchise.name : "#{franchise.full_name} (#{franchise.name})")
        prepared.analysis.to_h.slice("visual_summary", "features").merge(
          "franchise" => named, "franchise_confidence" => "high",
          "characters" => prepared.character.present? ? [ { "name" => prepared.character, "confidence" => "high" } ] : []
        )
      end
    end
  end
end
