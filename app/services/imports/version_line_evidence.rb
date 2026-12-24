module Imports
  # How many prepared products have a variant with a lettered edition, and
  # for how many of them something says what every letter stands for (#117):
  # the free count of `bin/rails imports:version_lines`, before and after a
  # deploy. It reads the database and the rule (Imports::VersionLines) and
  # nothing else: it asks no model, writes no row and queues no job, and it
  # counts a product whose step has not run yet as the step would find it.
  #
  #   Imports::VersionLineEvidence.new.counts
  #   # => Counts(lettered: 9, explained: 3, in_shop: 6, in_shop_explained: 1, translate: 2, ask: 1, ask_ready: 1, ask_translate: 0)
  #
  # It also counts the products whose description is asked for again in the
  # other languages because of these lines (Steps::TranslateDescription):
  # one question to a model each, only for products the shop does not have.
  # And those a model is asked about the photos of (Steps::ExplainVersions):
  # one question each, likewise.
  class VersionLineEvidence
    # lettered: prepared products with a listing and an active variant that
    # holds a letter; explained: of them, those where every letter has a
    # line, the rule's or a person's; in_shop, in_shop_explained: the same
    # two among the products the shop has. translate: those the shop does
    # not have, with a description and a line that is words and no name and
    # lacks a translation. ask: those a run would ask a model about, for a
    # letter the supplier's words leave open; none that is held or excluded.
    # ask_ready: of those, the ones that are ready now, which wait where the
    # model cannot be asked. ask_translate: of those, the ones that have
    # their description already and are not among translate: one question
    # more each, if the photos give lines that are words.
    Counts = Data.define(:lettered, :explained, :in_shop, :in_shop_explained, :translate, :ask, :ask_ready, :ask_translate)
    # As the migration finds them (RecordVersionLinesBefore::LETTERED): the
    # rule itself decides, this only narrows what is loaded.
    LETTERED = "^(.*[^[:space:]][[:space:]]+)?[A-Z]$".freeze

    def counts
      values = ShopValues.new
      found = products.filter_map do |prepared|
        rule = VersionLines.for(prepared, values: values)
        next if rule.letters.empty?

        translate = translate?(prepared, rule, values)
        ask = ask?(prepared)
        { in_shop: prepared.shop_product.present?, explained: explained?(prepared, rule), translate: translate, ask: ask,
          ask_ready: ask && prepared.state == "ready", ask_translate: ask && prepared.copy.present? && !translate }
      end
      count = ->(key) { found.count { |row| row[key] } }
      Counts.new(
        lettered: found.size, explained: count[:explained], in_shop: count[:in_shop], in_shop_explained: found.count { |row| row[:in_shop] && row[:explained] },
        translate: count[:translate], ask: count[:ask], ask_ready: count[:ask_ready], ask_translate: count[:ask_translate]
      )
    end

    private

    def products
      ids = PreparedVariant.active.where("edition ~ ?", LETTERED).select(:prepared_product_id)
      PreparedProduct.where(id: ids).includes(:shop_product, :franchise, :version_lines, :variants, :images, supplier_product: %i[supplier variants]).find_each.select(&:supplier_product)
    end

    # The step's own word, with model work taken as on.
    def ask?(prepared)
      return false if prepared.held? || prepared.eligibility == "excluded"

      context = Context.new(prepared: prepared, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
      Steps::ExplainVersions.new(context).asks_photos?
    end

    # The lines the photos gave the letters the rule leaves open.
    def from_photos(prepared, rule) = prepared.version_lines.select { |row| row.source == "photos" && !row.locked?("text") && row.text.present? && rule.missing.include?(row.label) }

    # The lines as the step would write them, with what the rows hold of
    # their translations; a person's stand for the rule's.
    def translate?(prepared, rule, values)
      return false if prepared.copy.blank? || prepared.shop_product

      rows = prepared.version_lines.index_by(&:label)
      lines = rule.lines.reject { |line| rows[line.label]&.locked?("text") }.map do |line|
        PreparedVersionLine.new(label: line.label, text: line.text, source: line.source, details: line.details, translations: rows[line.label]&.translations, locked_fields: rows[line.label]&.locked_fields || [])
      end
      lines += rows.values.select { |row| row.locked?("text") } + from_photos(prepared, rule)
      by_label = lines.index_by(&:label)
      VersionLines.translatable(lines, prepared.active_variants.to_a, LineNames.for(prepared, values: values)).any? do |label, _text|
        PreparedVersionLine::LANGUAGES.keys.any? { |language| by_label[label].needs_translation?(language) }
      end
    end

    # A person's line stands for the rule's; a line a person emptied is
    # none, and nor is one whose letter moved to other variants since.
    def explained?(prepared, rule)
      variants = prepared.active_variants.to_a
      written = prepared.version_lines.select { |row| row.locked?("text") }.index_by(&:label)
      return false if written.values.any? { |row| VersionLines.outdated?(row, variants) }

      open = rule.missing - from_photos(prepared, rule).map(&:label)
      rule.letters.all? { |letter| written.key?(letter) ? written[letter].text.present? : open.exclude?(letter) }
    end
  end
end
