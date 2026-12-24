module Imports
  module Steps
    # What the letters of the product's variants stand for, as the
    # description says it: "A: Kim Dokja" (owner, 2026-12-23, #117;
    # docs/IMPORT.md, "What the letters stand for"; Imports::VersionLines).
    # The lines are the supplier's words, from the option values and from the
    # labelled lines of its description, by code. The only step that writes a
    # line's text; the step "translation" writes its translations.
    #
    # Where those words leave a letter open, the approved photos are asked
    # what sets the versions apart (Ai::Tasks::DescribeVersions; owner,
    # 2026-12-23): one question, whose phrases are used where every check of
    # code holds, for all versions of the option or for none. They fill the
    # open letters alone, with the origin "model", and give way to the
    # supplier's words and to a person's. An answer that does not hold is no
    # line, noted like a letter without a source, and nothing waits for it.
    # What the answer came to is kept in the step's record (details,
    # "photos"), so that it is asked once for the same photos and words.
    # Not asked while a photo waits for a person's decision: the version may
    # be shown there. By itself only while the shop does not have the product: a
    # line reaches the shop with the write that creates it. A product of the
    # shop keeps the lines the photos gave it, and is asked about only where
    # a person pressed the button for it (PreparedProduct#version_photos_asked_at;
    # Imports::Decisions#ask_version_photos): once, and nothing waits for it
    # there. What keeps the question from being asked is noted instead.
    #
    # A line a person wrote is theirs and left alone, row and all; where its
    # letter moved to other variants since, it is kept, not sent and noted
    # (VersionLines.outdated?). A letter nothing says the meaning of gets
    # no line and a note, and nothing waits for it. A row whose label no active variant holds is kept as it
    # is, so that a person's text is there when the variant returns.
    #
    # It writes import tables only, also for a product the shop has: what
    # the shop has of a description is not changed by it.
    class ExplainVersions < Base
      step "version_lines"
      requires "variant_values"

      # The record a migration wrote for every product without a lettered
      # variant that was prepared before the step existed. It is no digest;
      # it holds while the product has no lettered variant.
      BEFORE = "before-version-lines".freeze
      # What the record keeps where the product's own budget is used up.
      NO_BUDGET = "budget".freeze
      # And where a product of the shop was not asked about although a
      # person wanted it: they may press the button again.
      NOT_ASKED = "not_asked".freeze

      NOT_ASKED_WHY = {
        "waiting_for_image_review" => "the photos are not reviewed yet", "ai_disabled" => "model work is switched off",
        "ai_not_configured" => "model work is not set up", "Images::ChangedError" => "a photo changed since it was approved"
      }.freeze

      # Whether a record of the step says the lines were written for the
      # product as it was then: succeeded, with a digest of its own (not
      # handed back by a decision, and not the marker of the deploy). Until
      # then a letter without a line is not "nothing says it": nobody looked.
      def self.written?(record) = record.present? && record.succeeded? && record.input_fingerprint.present? && record.input_fingerprint != BEFORE

      # #askable? of a prepared product, for a page and a decision.
      def self.askable?(prepared)
        product = prepared.supplier_product or return false
        new(Context.new(prepared: prepared, product: product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)).askable?
      end

      # The rule; the variants that hold a letter or a set, with the keys of
      # their listing's variants, their editions and option values; every
      # value the listing offers of the option that tells the letters
      # apart; what the description's lines labelled with the letters say,
      # and every letter its lines are labelled with; and the lines a person
      # set, with the variants their label was on, and those they set in
      # another language, with the English line each is of. Not the lines the
      # step writes itself. A product without a letter reads nothing of the
      # variants and nothing of the rule: its input moves with neither, so
      # that a later change of the rule makes no such product due. Where a
      # set is the set of two options that are put together (#116), that is
      # named too: it rests on the shop's entries and the listing's title.
      # So are the supplier's words for the extra the "Exclusive" editions
      # stand for, where they do: that rests on who gave the editions too.
      # And what the photos are asked with, only where they are (#question):
      # the input of every other product is what it was.
      def input = words_read.merge({ "photos" => question }.compact)

      def words_read
        lettered = rule.letters.any?
        {
          "rule" => (VersionLines::VERSION if lettered),
          "variants" => lettered ? rule.labelled.map { |variant| [ variant.edition, variant.variant_key, variant.options.sort ] }.sort : [],
          "offered" => rule.offered,
          "description" => { "worded" => rule.worded, "labels" => rule.labelled_letters },
          "locked" => prepared.version_lines.select { |row| row.locked?("text") }.map { |row| [ row.label, row.text, row.details.to_h["held_by"] ] }.sort_by(&:first)
        }.merge({ "pair_sets" => rule.pair_sets, "extra" => rule.extra, "translations" => own_translations.presence }.compact)
      end

      # The marker of the migration holds only while no variant holds a
      # letter: a product that gets one is due. A product that came into the shop keeps the record its lines were
      # written with, while what the rule reads of the words is the same:
      # nothing is due because the photos are no longer asked. Not a record
      # that waits for a model or failed: the step then runs without one.
      def alternate_fingerprints
        return [ BEFORE ] if rule.letters.empty?
        return [] unless prepared.shop_product && answered && answered["words"] == words_digest

        record.succeeded? || record.blocked_reason == "waiting_for_variant_values" ? [ record.input_fingerprint ].compact : []
      end

      # The answer of the photos outlives a run that is blocked or fails.
      def carried_details = { "photos" => answered }.compact

      # Whether a run would ask a model about the photos now: for the free
      # count (Imports::VersionLineEvidence).
      def asks_photos? = question.present? && !answered_already? && photos.any? && !undecided?

      # Whether the button "Ask the photos" is offered for a product of the
      # shop: a letter is open, there is something to show, and no answer to
      # this very question is there yet. It asks nobody.
      def askable?
        return false if prepared.shop_product.nil? || prepared.held? || !self.class.written?(record) || !reviewed? || undecided? || photos.empty?

        rule.asks?(open_letters) && !(answered.present? && answered["of"] == digest_of(asked_with) && !again?)
      end

      def call
        seen = (question ? read_photos : answered)&.merge("words" => words_digest)
        found = [ *rule.lines, *photo_lines(seen) ].index_by(&:label)
        rows = prepared.version_lines.index_by(&:label)
        PreparedVersionLine.transaction do
          rule.labels.each do |label|
            line = found[label]
            row = rows[label] || (prepared.version_lines.build(label: label) if line) or next
            rows[label] = row
            # A person's line: neither its text nor where code would take one from.
            next if row.locked?("text")

            row.prepare(line&.origin || "derived", text: line&.text)
            row.assign_attributes(source: line&.source, details: line&.details || {})
            row.save! if row.changed?
          end
        end
        prepared.update_columns(version_photos_asked_at: nil) if prepared.version_photos_asked_at
        report(rows, seen)
      end

      private

      def asked_by_person? = prepared.shop_product.present? && prepared.version_photos_asked_at.present?

      def rule = @rule ||= VersionLines.for(prepared, product)

      # The step's record as it was before this run took it.
      def record
        return @record if defined?(@record)

        @record = prepared.steps.find_by(name: self.class.step_name)
      end

      # What an earlier run found in the photos, or nil.
      def answered = @answered ||= record&.details.to_h["photos"]

      def words_digest = @words_digest ||= Fingerprint.digest(words_read)

      # The letters the supplier's words leave open and no person settled.
      def open_letters
        @open_letters ||= rule.missing - prepared.version_lines.select { |row| row.locked?("text") }.map(&:label)
      end

      # What the photos are asked with, or nil where nothing is asked: the
      # listing's title and character, the versions with the supplier's
      # values, the lines of its description, the photos, and whether the
      # content review succeeded and a photo waits for a person, so that the
      # step is due once either is settled.
      def question
        return @question if defined?(@question)

        @question = (asked_with if (prepared.shop_product.nil? || asked_by_person?) && rule.asks?(open_letters))
      end

      def asked_with
        {
          "title" => product.original_title, "character" => product.character, "option" => rule.option, "versions" => versions_asked, "alone" => rule.only_versions?,
          "description" => description.lines, "photos" => photos.map(&:sha256), "reviewed" => reviewed?, "undecided" => undecided?
        }
      end

      # Which value each letter is on, and of which listing: what a phrase is
      # about, whatever becomes of the photos.
      def versions_asked = rule.versions.map { |version| [ version.label, version.value ] }
      def about = { "listing" => product.id, "option" => rule.option, "versions" => versions_asked }

      def digest_of(asked) = Fingerprint.digest(asked.merge("rule" => VersionLines::VERSION))
      def question_digest = @question_digest ||= digest_of(question)
      def answered_already? = answered.present? && answered["of"] == question_digest
      # An earlier run's answer to this very question; not where the
      # product's own budget stopped it, or it was not asked at all: that a
      # later run may ask again.
      def answer_holds? = answered_already? && !again?
      def again? = [ NO_BUDGET, NOT_ASKED ].include?(answered["result"])
      def description = @description ||= ListingDescription.for(product)
      def photos = @photos ||= Ai::Photos.spread(prepared.images.to_a, Ai::Prompts::VersionLines::MAX_PHOTOS)
      def undecided? = prepared.images.any?(&:manual_review?)
      def reviewed? = prepared.steps.find_by(name: Pipeline::REVIEW)&.succeeded? || false

      # What the photos say of the versions, as the record keeps it. One
      # call, outside any transaction; none where an earlier run has the
      # answer to this very question, or where there is nothing to show.
      def read_photos
        return answered if answer_holds?

        unless reviewed?
          context.require_model!
          raise Blocked, Pipeline::WAITING_FOR_REVIEW
        end
        return kept("undecided", "a photo waits for a person's decision") if undecided?
        return kept("no_photos", "no photo is approved") if photos.empty?

        context.require_model!
        answer = Ai::Tasks::DescribeVersions.new(client: context.client).call(
          product, rule: rule, title: product.original_title, names: names, description: description,
          photos: photos.map { |image| Ai::Photos.part(image.verdict, workspace: context.workspace) }
        )
        lines = answer.lines.transform_values { |line| { "text" => line.text, "photos" => line.photos.map { |number| photos[number - 1].sha256 }, "identified_by" => line.identified_by } }
        kept(answer.result, answer.why, "shown" => photos.size, "cached" => answer.cached, "lines" => lines.presence)
      rescue Ai::BudgetExceededError => e
        # The product's own budget is used up for weeks: the letter is left
        # without a source, as where the photos do not tell (owner: a note,
        # and nothing waits). Any other budget is the next day's or run's.
        raise unless e.limit == :product || prepared.shop_product

        kept(NO_BUDGET, e.limit == :product ? "this product's budget for model work is used up" : "the budget for model work is used up")
      rescue StandardError => e
        # The shop has the product: its stock and prices go on, nothing waits
        # for a letter, and the button is there again, whatever went wrong. A
        # supplier that refuses ends the run all the same (AGENTS.md, rule 7).
        raise if prepared.shop_product.nil?

        @refused = e.is_a?(Http::BlockedError) || e.is_a?(Http::RobotsDisallowedError)
        EventLog.warn("import.photos_not_asked", prepared_product: prepared.id, error: e.class.name) unless e.is_a?(Blocked)
        kept(NOT_ASKED, NOT_ASKED_WHY.fetch(e.is_a?(Blocked) ? e.reason : e.class.name, "the question failed"))
      end

      # The names a phrase must not have: of the listing's title and
      # character, and of the franchise with every character it is known by.
      def names
        franchise = prepared.franchise || (context.directory.find(product.franchise) if product.franchise)
        characters = [ product.character, prepared.character, *franchise&.characters&.pluck(:name) ].compact.uniq
        LineNames.new(title: product.original_title, characters: characters.join(" & "), franchises: [ product.franchise, franchise&.name, franchise&.official_name ], values: ShopValues.new)
      end

      def kept(result, why, **more)
        { "of" => question_digest, "about" => about, "result" => result, "why" => why }.merge(more.stringify_keys).compact
      end

      # What the photos say of the letters the supplier's words leave open,
      # as lines: all of them or none. seen: as #read_photos keeps it.
      def photo_lines(seen)
        return [] if seen.nil? || !about?(seen) || rule.disputed(open_letters).any? || clash?(seen)

        seen["lines"].to_h.slice(*rule.missing).map do |label, line|
          details = { "option" => rule.option, "value" => rule.values[label], "photos" => line["photos"], "identified_by" => line["identified_by"] }
          VersionLines::Line.new(label: label, text: line["text"], source: "photos", origin: "model", details: details)
        end
      end

      # Whether the answer is about the versions there are now: the letters
      # on the same values of the same listing. One that went since takes
      # nothing from the others; one that came was not compared with them.
      def about?(seen) = seen["about"].slice("listing", "option") == about.slice("listing", "option") && (versions_asked - seen["about"]["versions"]).empty?

      # Whether an open letter would get the words another letter has from
      # the supplier or a person: they would not tell the two apart.
      def clash?(seen)
        taken = rule.lines.map(&:text) + prepared.version_lines.select { |row| row.locked?("text") && rule.labels.include?(row.label) }.filter_map(&:text)
        seen["lines"].to_h.slice(*open_letters).values.map { |line| Names.slug(line["text"]) }.intersect?(taken.map { |text| Names.slug(text) })
      end

      # What a person wrote in another language, [[label, language, the English line it is of], …].
      def own_translations
        prepared.version_lines.flat_map do |row|
          PreparedVersionLine::LANGUAGES.keys.filter_map { |language| [ row.label, language, row.translations.dig(language, "of") ] if row.locked?(PreparedVersionLine.field_of(language)) && row.translations.to_h[language] }
        end.sort
      end

      # The lines a person wrote in another language for another English
      # line than there is now, ["A (German)", …].
      def outdated_translations(rows)
        rows.values_at(*rule.labels).compact.flat_map do |row|
          PreparedVersionLine::LANGUAGES.filter_map { |language, name| "#{row.label} (#{name})" if row.translation_outdated?(language) }
        end
      end

      # A person's line whose label moved to other variants is neither
      # missing nor a line: it is theirs, kept, and not sent until they say
      # so again (VersionLines.outdated?).
      def report(rows, seen)
        letters = rule.letters
        outdated = rule.labels.select { |label| rows[label] && VersionLines.outdated?(rows[label], prepared.active_variants) }
        # A person's line, outdated or not, is theirs: its letter is not missing.
        missing = letters.reject { |letter| rows[letter]&.locked?("text") || rows[letter]&.text.present? }
        notes = []
        notes << reason("version_lines_missing", missing_detail(missing, seen)) if missing.any?
        unnamed = rule.unnamed_extra unless rows[VersionLines::EXCLUSIVE]&.locked?("text")
        notes << reason("version_lines_missing", unnamed_detail(unnamed)) if unnamed
        notes << reason("version_lines_outdated", outdated_detail(outdated)) if outdated.any?
        translations = outdated_translations(rows)
        notes << reason("version_lines_outdated", outdated_translations_detail(translations)) if translations.any?
        lines = (rule.labels - outdated).filter_map { |label| [ label, rows[label].locked?("text") ? "person" : rows[label].source ] if rows[label]&.text.present? }.to_h
        outcome(details: { "letters" => letters, "option" => rule.option, "lines" => lines, "missing" => missing, "outdated" => outdated.presence, "outdated_translations" => translations.presence, "photos" => seen }.compact, notes: notes, refused: @refused || false)
      end

      def outdated_detail(labels)
        one = labels.one?
        "A person wrote the #{one ? 'line' : 'lines'} of #{labels.to_sentence} when #{one ? 'it was' : 'they were'} on other variants than now: " \
          "#{one ? 'it is' : 'they are'} kept and not sent. Under \"What the letters stand for\", confirm #{one ? 'it' : 'them'}, change #{one ? 'it' : 'them'} or unlock #{one ? 'it' : 'them'}."
      end

      def outdated_translations_detail(lines)
        one = lines.one?
        "A person wrote the #{one ? 'line' : 'lines'} of #{lines.to_sentence} for another English line than there is now: #{one ? 'it is' : 'they are'} kept and not sent. " \
          "Under \"What the letters stand for\", confirm #{one ? 'it' : 'them'}, change #{one ? 'it' : 'them'} or unlock #{one ? 'it' : 'them'}."
      end

      def unnamed_detail(words)
        "The description does not say what \"#{VersionLines::EXCLUSIVE}\" adds: the supplier calls the extra \"#{words.truncate(PreparedVersionLine::LIMIT)}\", which names no thing code is sure of. " \
          "Write the line under \"What the letters stand for\"."
      end

      # seen: what the photos said, where they were asked about.
      def missing_detail(letters, seen)
        one = letters.one?
        why = (seen["why"] || ("a version would have the words of another letter" if clash?(seen))) if question && seen
        photos = ", and the photos do not settle it (#{why})" if why
        disputed = prepared.shop_product ? [] : rule.disputed(open_letters)
        photos = ", and the photos are not asked, because its lines labelled #{disputed.to_sentence} give no one clear text" if disputed.any?
        "The description does not say what #{letters.to_sentence} #{one ? 'stands' : 'stand'} for: neither the supplier's option values nor a labelled line of its " \
          "description names #{one ? 'it' : 'them'}#{photos}. Write the #{one ? 'line' : 'lines'} under \"What the letters stand for\"."
      end
    end
  end
end
