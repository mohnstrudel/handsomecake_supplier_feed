module Imports
  module Steps
    # The description in the shop's other languages (Ai::Tasks::Translate).
    # A language whose translation is incomplete is not stored.
    class TranslateDescription < Base
      step "translation"
      requires "copy"

      def input
        { "copy" => prepared.copy, "locked" => prepared.locked?("translations") }
      end

      def call
        return outcome(details: { "locked" => true }) if prepared.locked?("translations")
        return store(nil, details: { "translated" => [] }) if prepared.copy.blank?

        context.require_model!
        result = Ai::Tasks::Translate.new(client: context.client).call(product, copy: prepared.copy)
        return store(nil, details: { "translated" => [] }, review: [ reason("translation_refused", result.refusal.to_s.truncate(200)) ]) if result.refused?

        complete = result.translations.except(*result.incomplete)
        review = result.incomplete.any? ? [ reason("translation_incomplete", "Incomplete: #{result.incomplete.join(', ')}.") ] : []
        store(complete.presence, details: { "translated" => complete.keys }, review: review)
      end

      private

      def store(translations, **parts)
        prepared.prepare("model", translations: translations)
        prepared.save!
        outcome(**parts)
      end
    end
  end
end
