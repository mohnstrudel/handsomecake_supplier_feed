module Imports
  module Steps
    # The English description (Ai::Tasks::WriteCopy), written from the names
    # as they were prepared and from what the analysis saw. The franchise is
    # given with its full title, so that the text keeps it where the title
    # of the product uses a short form.
    class WriteDescription < Base
      step "copy"
      requires "identity"

      # How many of the money amounts found a person is shown.
      MONEY_SHOWN = 3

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
        # A price has no place in a description, whatever the rules of the
        # wording say: the shop shows it elsewhere, and a description is not
        # written again when it changes.
        review << reason("copy_money_amount", money(result.money_amounts)) if result.money_amounts.any?
        store(result.copy, details: { "written" => true, "words" => result.word_count, "instructions" => result.wording.version }, review: review)
      end

      private

      # What a person is shown, in the order of the description. The same
      # text gives the same sentence, so that an acceptance holds for it.
      def money(found)
        shown = found.first(MONEY_SHOWN).map { |where, amount| "\"#{amount.truncate(30)}\" in #{where}" }
        more = found.size > MONEY_SHOWN ? " and #{found.size - MONEY_SHOWN} more" : ""
        "The description names #{found.size == 1 ? 'a money amount' : 'money amounts'}: #{shown.to_sentence}#{more}. " \
          "Correct the description where this is a price, or accept the finding."
      end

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
