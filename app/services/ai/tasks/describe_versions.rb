module Ai
  module Tasks
    # What the photos say a letter of the variants stands for (owner,
    # 2026-12-23, #117; docs/AI.md, "What the photos say of a letter";
    # docs/IMPORT.md, "The photos as a source"): one question about the
    # lettered versions of an option (Prompts::VersionLines), checked by code.
    # A phrase is used only where every check holds for every version that
    # was asked about; otherwise none is:
    #
    # 1. no refusal, every version answered once and no other, in the form
    #    the question asks for, its photos and lines among those shown;
    # 2. every version is in a photo and known there: by a label; by its own
    #    words, where it has some; by a line of the supplier's description,
    #    only where code finds that the line names it; or as the remaining
    #    one of exactly two versions the option has, whose other is known in
    #    one of these ways;
    # 3. the model was sure of every version (SURE, a constant);
    # 4. the versions contain the same: where they do not, that is the
    #    question about the variants (Imports::VariantScope), and what it
    #    did not grant is not written here;
    # 5. the phrase is short and plain (#fault_of_phrase): one to
    #    six words, at most 60 characters, letters only, no letter of a
    #    version, no word that compares or grades (COMPARING), no
    #    capitalised word the listing's title and character do not have, and
    #    nothing the rule refuses in any line (VersionLines#passes?);
    # 6. no two versions have the same phrase. That none has the line another
    #    letter has already is asked by the step, whenever it uses them.
    class DescribeVersions
      SURE = "high".freeze
      YES = "yes".freeze
      ANCHORS = %w[label words description].freeze
      REMAINING = "remaining".freeze
      # A phrase is of Latin letters, with what joins words: a digit, a sign,
      # or a name in another script is none.
      PLAIN = /\A\p{Latin}[\p{Latin}\s,'’-]*\z/
      # Words that say how a version compares, how much it contains or how it
      # is sold, or that say nothing of it: beside the words for a tier
      # (VariantProposal::SCOPE_WORDS). A closed list, each with an example
      # in the spec.
      COMPARING = %w[
        larger bigger smaller more less extra additional bonus upgraded premium limited
        other another different same version variant edition
      ].freeze

      # lines: { label => Line } for every version asked about, or empty.
      # result: "answered" (the phrases are used), "unsure" (a check failed),
      # "refused", "unusable" (cut off or garbled) or "unavailable" (a photo
      # is gone or cannot be read). why: what kept the phrases from being
      # used, a sentence without its full stop, or nil.
      Line = Data.define(:text, :photos, :identified_by)
      Result = Data.define(:result, :lines, :why, :cached)

      def initialize(client:, model: FeedSettings.ai_variant_model)
        @client = client
        @model = model
      end

      # rule: Imports::VersionLines of the product. names: the texts whose
      # capitalised words a phrase may have (the listing's title and
      # character). photos: image parts of approved photos (Ai::Photos).
      # description: the supplier's, as code cut it
      # (Imports::ListingDescription).
      def call(product, rule:, title:, names:, photos:, description:)
        @rule = rule
        @versions = rule.versions
        @names = names.flat_map { |name| words(name) }.uniq
        @photos = photos.size
        @description = description
        result = @client.call(
          Prompts::VersionLines.request(title: title, option: rule.option, values: @versions.map(&:value), photos: photos, model: @model, description: description.lines),
          product: product
        )
        return none("refused", "the model gave no answer (it refused)", result.cached?) if result.refused?

        answers = Array(result.output["versions"])
        fault = form_fault(result.output, answers)
        answers = answers.sort_by { |answer| answer["version"] } unless fault
        fault ||= known_fault(answers) || contents_fault(result.output, answers) || phrase_fault(answers)
        return none("unsure", fault, result.cached?) if fault

        lines = @versions.zip(answers).to_h { |version, answer| [ version.label, Line.new(text: phrase(answer), photos: answer["photos"].sort, identified_by: answer["identified_by"]) ] }
        Result.new(result: "answered", lines: lines, why: nil, cached: result.cached?)
      rescue UnusableAnswerError
        none("unusable", "the model's answer was cut off or not usable", false)
      rescue Images::ChangedError
        # Another file than the review approved is no missing photo: its
        # content review is due again (Imports::Pipeline; #120).
        raise
      rescue Http::NotFoundError, Images::Error
        # A refusal by the image host is not caught: it ends the run
        # (AGENTS.md, rule 7).
        none("unavailable", "a photo could not be had", false)
      end

      private

      def none(result, why, cached) = Result.new(result: result, lines: {}, why: why, cached: cached)

      # Check 1.
      def form_fault(output, answers)
        return "the model's answer is not in the form the question asks for" unless Prompts::VersionLines::SAME.include?(output["same_contents"]) && answers.all? { |answer| well_formed?(answer) }

        "the model did not answer once for every version" unless answers.map { |answer| answer["version"] }.sort == (1..@versions.size).to_a
      end

      def well_formed?(answer)
        answer.is_a?(Hash) && answer["version"].is_a?(Integer) && numbers?(answer["photos"], @photos) && numbers?(answer["lines"], @description.size) &&
          Prompts::VersionLines::IDENTIFIED_BY.include?(answer["identified_by"]) && Prompts::VersionLines::CERTAINTY.include?(answer["certainty"]) &&
          (answer["sets_apart"].nil? || answer["sets_apart"].is_a?(String))
      end

      def numbers?(list, max) = list.is_a?(Array) && list.all? { |number| number.is_a?(Integer) && number.between?(1, max) } && list.uniq.size == list.size

      # Check 2.
      def known_fault(answers)
        return "a version is in no photo" if answers.any? { |answer| answer["photos"].empty? }

        known = @versions.zip(answers).map { |version, answer| anchored?(version, answer) }
        return if known.all?
        return if known.one? && @versions.size == 2 && @rule.only_versions? && answers[known.index(false)]["identified_by"] == REMAINING

        "the photos do not say which version is which"
      end

      def anchored?(version, answer)
        case answer["identified_by"]
        when "label" then true
        when "words" then @rule.worded?(version.value)
        when "description" then !@rule.parts_listed? && answer["lines"].intersect?(@description.naming(version.value))
        else false
        end
      end

      # Checks 3 and 4.
      def contents_fault(output, answers)
        return "the model was not sure of what the photos show" unless answers.all? { |answer| answer["certainty"] == SURE }

        "the photos do not show versions that contain the same" unless output["same_contents"] == YES
      end

      # Checks 5 and 6.
      def phrase_fault(answers)
        phrases = answers.map { |answer| phrase(answer) }
        return "the model found nothing that sets every version apart" if phrases.any?(&:empty?)
        return "the model's words for a version are not usable" unless phrases.all? { |text| usable?(text) }

        "two versions would have the same words" unless phrases.map { |text| words(text) }.uniq.size == phrases.size
      end

      def phrase(answer) = answer["sets_apart"].to_s.squish.delete_suffix(".")

      def usable?(text)
        said = words(text)
        text.size <= Prompts::VersionLines::MAX_LENGTH && text.split.size <= Prompts::VersionLines::MAX_WORDS && text.match?(PLAIN) &&
          !said.intersect?(COMPARING) && !said.intersect?(Imports::VariantProposal::SCOPE_WORDS) && !said.intersect?(@versions.map { |version| version.label.downcase }) &&
          names_nobody?(text) && @rule.passes?(text)
      end

      # A model names no character from a picture: a word with a capital is
      # one the listing has, or a letter that begins a word ("T-shirt").
      def names_nobody?(text) = text.scan(/\p{L}+(?:-(?=\p{L}))?/).grep(/\p{Lu}/).all? { |word| word.match?(/\A\p{Lu}-\z/) || (words(word) - @names).empty? }

      def words(text) = Imports::Names.slug(text).split("-")
    end
  end
end
