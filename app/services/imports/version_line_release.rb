module Imports
  # A person's word that the lines of the letters may be added to the
  # description the shop has (owner, 2026-12-23, #117: "Products the shop
  # already has: the app shows the finished text per product, and a person
  # releases it. Nothing in the shop changes by itself."; docs/IMPORT.md,
  # "Products the shop has").
  #
  #   release = Imports::VersionLineRelease.new(prepared)
  #   release.lines     # => { "en" => [["A", "Tokomaki"], …], "de" => […], "fr" => […] }: what would be added
  #   release.refusal   # => why they cannot be released now, as a sentence, or nil
  #   release.holds?    # whether a person released exactly these, for the product of the shop it is linked to
  #
  # The release is of a text, not of a product: it keeps the lines, and once
  # one of them is another, it holds no longer. Imports::Decisions writes
  # it, and Shopify::ReleasedLines says what a push makes of it.
  #
  # Beside it stands what became of it, as facts (Shopify::Push writes them
  # under the product's lock, through #sent!, #refused!, #seen! and #found!;
  # a new release begins without them):
  #
  #   release.done       # => { "en" => "there", "de" => "sent" }: the app sent the block, or a reading saw it. Not added there again
  #   release.found      # => { "complete" => …, "explained" => …, "lacking" => …, "problems" => […] }: the last reading, {} before one
  class VersionLineRelease
    SENT = "sent".freeze
    THERE = "there".freeze
    LANGUAGES = [ "en", *PreparedVersionLine::LANGUAGES.keys ].freeze

    def initialize(prepared)
      @prepared = prepared
    end

    def lines = @lines ||= LANGUAGES.index_with { |language| @prepared.version_lines_for(language) }

    # What a page shows and a form carries, so that a person releases what they saw.
    def digest = Fingerprint.digest(lines)

    def released? = record.present?
    def by = record["by"]
    def at = record["at"] && Time.iso8601(record["at"])

    # What the decision stores. done: the languages the app sent exactly
    # these lines in before any release (Shopify::ReleasedLines.sent_before).
    def to_record(by:, at:, done: {}) = { "by" => by, "at" => at.utc.iso8601(6), "shop_product" => @prepared.shop_product.shopify_product_id, "lines" => lines, "done" => done.presence }.compact

    def done = record["done"].to_h
    def found = record["found"].to_h
    def complete? = found["complete"] == true

    # Right before the block is sent, so that a lost answer counts. Returns
    # the languages it was not sent in before.
    def sent!(languages) = (languages - done.keys).tap { |more| write("done" => done.merge(more.index_with(SENT))) if more.any? }

    # The shop refused what #sent! said: nothing was added.
    def refused!(languages) = (write("done" => done.except(*languages)) if languages.any?)

    # A reading of the shop saw the block there.
    def seen!(languages)
      more = languages.reject { |language| done[language] == THERE }
      write("done" => done.merge(more.index_with(THERE))) if more.any?
    end

    # What a reading of the shop says of the released lines as a whole.
    def found!(**facts)
      facts = facts.stringify_keys
      write("found" => facts) unless found == facts
    end

    def holds? = released? && same? && refusal.nil?

    # Whether the released lines are those there are now, for the shop's product it is linked to now.
    def same? = record["lines"] == lines && record["shop_product"] == @prepared.shop_product&.shopify_product_id

    # Why nothing may be released, and nothing released may be written, now.
    def refusal
      return @refusal if defined?(@refusal)

      @refusal = find_refusal
    end

    private

    def record = @prepared.version_lines_release.to_h

    # Facts beside the release that stands, never beside another one: the
    # row is read again. Nothing of the product itself changes.
    def write(facts)
      stored = PreparedProduct.where(id: @prepared.id).pick(:version_lines_release).to_h
      return unless stored.present? && stored["at"] == record["at"]

      @prepared.update_columns(version_lines_release: stored.merge(facts))
    end

    def find_refusal
      return "The shop does not have this product yet: it gets the lines when it is created." if @prepared.shop_product.nil?
      return "This product was taken in for its stock only: the app writes nothing else of it." if @prepared.stock_only?
      return "The product is on hold. Release it first." if @prepared.held?

      labels = VersionLines.labels(@prepared.active_variants.map(&:edition))
      return "No variant of this product has a letter." if labels.empty?
      return "The lines have to be written first. Press \"Prepare again\" and wait until it is done." unless written?

      missing = labels - lines["en"].map(&:first) - left_empty(labels)
      return "There is no line for #{missing.to_sentence} yet. Write it first." if missing.any?

      open = untranslated
      "There is no #{open.map { |language, own| "#{PreparedVersionLine::LANGUAGES.fetch(language)} line for #{own.to_sentence}" }.to_sentence(two_words_connector: ' and no ', last_word_connector: ' and no ')} yet. Write it first." if open.any?
    end

    # A set or an "Exclusive" a person wants no line for. A letter always needs one.
    def left_empty(labels)
      @prepared.version_lines.select { |row| row.text.blank? && row.locked?("text") }.map(&:label) & labels & [ VersionLines::COMBO, VersionLines::EXCLUSIVE ]
    end

    # Whether the step wrote the lines for the product as it is now.
    def written?
      Steps::ExplainVersions.written?(@prepared.steps.detect { |step| step.name == "version_lines" }) && !Pipeline.new(@prepared).due?("version_lines")
    end

    # { language => [label, …] }: the lines that are words and no names, and
    # that nobody has put into the language. The app translates the lines of
    # a product of the shop no more, so a person writes them; one a person
    # left empty is the English one by their word.
    def untranslated
      rows = @prepared.version_lines.index_by(&:label)
      words = VersionLines.translatable(@prepared.version_lines.to_a, @prepared.active_variants.to_a, LineNames.for(@prepared))
      PreparedVersionLine::LANGUAGES.keys.index_with { |language| words.map(&:first).select { |label| rows[label].needs_translation?(language) } }.compact_blank
    end
  end
end
