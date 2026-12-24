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
    # 5. the phrase is short and plain (#usable?): one to six words, at most
    #    60 characters, unaccented letters only, no letter of a version, no
    #    word of the closed lists below (REFUSED), no name the listing or
    #    its franchise has, no capitalised word but the first, which is
    #    written small, and nothing the rule refuses in any line
    #    (VersionLines#passes?);
    # 6. no two versions have the same phrase. That none has the line another
    #    letter has already is asked by the step, whenever it uses them.
    class DescribeVersions
      SURE = "high".freeze
      YES = "yes".freeze
      ANCHORS = %w[label words description].freeze
      REMAINING = "remaining".freeze
      # A phrase is of the letters of English, with what joins words: a
      # digit, a sign, an accent or another script is none. That is all code
      # asks of the language: there is no word list of one.
      PLAIN = /\A[A-Za-z][A-Za-z\s,'’-]*\z/
      # The closed lists of words that refuse a phrase, and with it the whole
      # answer: each has a refused and an accepted example in the spec.
      # How a version compares or is sold, or a word that says nothing of it:
      # beside the words for a tier (VariantProposal::SCOPE_WORDS).
      COMPARING = %w[
        larger bigger smaller more less extra additional bonus upgraded premium limited
        other another different same identical similar version variant edition
      ].freeze
      # What one version has and another lacks, or how many: the versions
      # then do not contain the same, whatever the model said of that.
      CONTENTS = (
        Imports::VariantPair::NEGATIONS + Imports::VariantPair::ONLY + %w[
          include includes including included plus added missing lacks lacking absent minus
          one two three four five six seven eight nine ten first second third
          single double triple twin dual pair both several multiple many few
        ]
      ).uniq.freeze
      # The photo, not the statue.
      PHOTO = %w[
        photo photos picture pictures image images gallery shot render screenshot label labelled labeled caption marked
        left right leftmost rightmost middle center centre row corner background foreground above below behind next view angle closeup
        see seen show shown shows showing visible pictured depicted displayed
      ].freeze
      # No answer.
      NO_ANSWER = %w[
        nothing null nil na none unknown unclear unsure uncertain unspecified specified undefined undetermined unidentified indistinguishable default tba tbd
      ].freeze
      # A price or a grade.
      GRADE = %w[
        cheap cheaper expensive pricey costly affordable price free paid luxury premium original better best worse worst superior quality official authentic special rare
      ].freeze
      # A guess.
      HEDGE = %w[or either maybe perhaps probably possibly presumably likely apparently looks seems appears resembles might could guess].freeze
      REFUSED = (COMPARING + CONTENTS + PHOTO + NO_ANSWER + GRADE + HEDGE).uniq.freeze
      # What is harmless although a word of it is not: a cut ("A-line" is no
      # version A), a side of the body, an ordinary pose or face. Closed,
      # each with an example in the spec.
      BODY = "arm|hand|leg|foot|knee|shoulder|eye"
      HARMLESS = /
        (?<![A-Za-z-])(?:
          a-line | t-shirts? | v-neck | one-piece | see-through | twin[\s-]?tails |
          (?:standard|normal)\s(?:pose|stance|face|expression|smile|eyes|hair|outfit) |
          (?:left|right)\s(?:#{BODY})(?!\s+side\b) |
          behind\s(?:the\s|her\s|his\s)?(?:back|head)
        )(?![A-Za-z-])
      /xi
      # The first letter of a phrase that begins with a capital, but for a
      # cut ("A-line skirt", "T-shirt").
      CAPITALISED = /\A[A-Z](?=[a-z]+(?![A-Za-z]))/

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

      # rule: Imports::VersionLines of the product. names: the names the
      # listing and its franchise have (Imports::LineNames), none of which a
      # phrase may have. photos: image parts of approved photos (Ai::Photos).
      # description: the supplier's, as code cut it
      # (Imports::ListingDescription).
      def call(product, rule:, title:, names:, photos:, description:)
        @rule = rule
        @versions = rule.versions
        @names = names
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

      def phrase(answer) = answer["sets_apart"].to_s.squish.delete_suffix(".").sub(CAPITALISED, &:downcase)

      def usable?(text)
        plain = text.gsub(HARMLESS, " ")
        said = words(plain)
        text.size <= Prompts::VersionLines::MAX_LENGTH && text.split.size <= Prompts::VersionLines::MAX_WORDS && text.match?(PLAIN) &&
          !said.intersect?(REFUSED) && !said.intersect?(Imports::VariantProposal::SCOPE_WORDS) && !said.intersect?(@versions.map { |version| version.label.downcase }) &&
          !plain.match?(/[A-Z]/) && !@names.any_in?(text) && @rule.passes?(text)
      end

      def words(text) = Imports::Names.slug(text).split("-")
    end
  end
end
