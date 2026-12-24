module Imports
  # How many prepared products have a variant with a lettered edition, and
  # for how many of them something says what every letter stands for (#117):
  # the free count of `bin/rails imports:version_lines`, before and after a
  # deploy. It reads the database and the rule (Imports::VersionLines) and
  # nothing else: it asks no model, writes no row and queues no job, and it
  # counts a product whose step has not run yet as the step would find it.
  #
  #   Imports::VersionLineEvidence.new.counts
  #   # => Counts(lettered: 9, explained: 3, in_shop: 6, in_shop_explained: 1, translate: 2)
  #
  # It also counts the products whose description is asked for again in the
  # other languages because of these lines (Steps::TranslateDescription):
  # one question to a model each, only for products the shop does not have.
  class VersionLineEvidence
    # lettered: prepared products with a listing and an active variant that
    # holds a letter; explained: of them, those where every letter has a
    # line, the rule's or a person's; in_shop, in_shop_explained: the same
    # two among the products the shop has. translate: those the shop does
    # not have, with a description and a line that is words and no name and
    # lacks a translation.
    Counts = Data.define(:lettered, :explained, :in_shop, :in_shop_explained, :translate)
    # As the migration finds them (RecordVersionLinesBefore::LETTERED): the
    # rule itself decides, this only narrows what is loaded.
    LETTERED = "^(.*[^[:space:]][[:space:]]+)?[A-Z]$".freeze

    def counts
      values = ShopValues.new
      found = products.filter_map do |prepared|
        rule = VersionLines.for(prepared, values: values)
        [ prepared.shop_product.present?, explained?(prepared, rule), translate?(prepared, rule, values) ] if rule.letters.any?
      end
      in_shop = found.select(&:first)
      Counts.new(
        lettered: found.size, explained: found.count(&:second), in_shop: in_shop.size, in_shop_explained: in_shop.count(&:second),
        translate: found.count(&:last)
      )
    end

    private

    def products
      ids = PreparedVariant.active.where("edition ~ ?", LETTERED).select(:prepared_product_id)
      PreparedProduct.where(id: ids).includes(:shop_product, :franchise, :version_lines, :variants, supplier_product: %i[supplier variants]).find_each.select(&:supplier_product)
    end

    # The lines as the step would write them, with what the rows hold of
    # their translations; a person's stand for the rule's.
    def translate?(prepared, rule, values)
      return false if prepared.copy.blank? || prepared.shop_product

      rows = prepared.version_lines.index_by(&:label)
      lines = rule.lines.reject { |line| rows[line.label]&.locked?("text") }.map do |line|
        PreparedVersionLine.new(label: line.label, text: line.text, source: line.source, details: line.details, translations: rows[line.label]&.translations, locked_fields: rows[line.label]&.locked_fields || [])
      end
      lines += rows.values.select { |row| row.locked?("text") }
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

      rule.letters.all? { |letter| written.key?(letter) ? written[letter].text.present? : rule.missing.exclude?(letter) }
    end
  end
end
