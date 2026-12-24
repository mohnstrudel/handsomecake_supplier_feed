module Admin
  # The products of the shop that have versions named by a letter while the
  # description there, as far as the app knows, does not say what each
  # letter stands for (#117; docs/IMPORT.md, "Products the shop has"): the
  # filter "Letters not explained in the shop" of Shop import. The one
  # reader of it: the rows and the numbers on the tabs take the same IDs.
  #
  # It reads the database and asks nobody. Where a person released the lines,
  # the last reading of the shop says it, of every language the shop has the
  # description in (Imports::VersionLineRelease#found). Else it is known from
  # what the app sent last (ShopPush#steps). A text that only names a letter
  # somehow does not explain it, and the product stays in the list; a
  # description nobody but the shop knows is not explained as far as the app
  # can tell.
  class UnexplainedLetters
    LETTERED = Imports::VersionLineEvidence::LETTERED
    SENT = "COALESCE(step->'variables'->'input'->>'descriptionHtml', step->'variables'->'product'->>'descriptionHtml')".freeze

    PRIMARY = Shopify::ReleasedLines::PRIMARY
    # What of a push the answer needs: the step, whether the shop could not be read after it, and the texts.
    COLUMNS = [
      "step->>'name'", "step->>'status'", "shop_pushes.steps @> '[{\"name\": \"shop\", \"status\": \"failed\"}]'", SENT, "step->'about'->'before'",
      "CASE WHEN step->>'name' = '#{Shopify::ReleasedLines::TRANSLATIONS_STEP}' THEN step->'variables'->'translations' END", "shop_pushes.problems"
    ].freeze

    def self.ids = new.ids

    def ids = products.reject { |prepared| explained?(prepared) }.map(&:id)

    private

    def products
      @products ||= PreparedProduct.prepared_for_shop.joins(:shop_product).where(id: PreparedVariant.active.where("edition ~ ?", LETTERED).select(:prepared_product_id))
                                   .includes(:shop_product, :variants).to_a
                                   .select { |prepared| letters(prepared).any? }
    end

    def letters(prepared) = prepared.active_variants.filter_map { |variant| Imports::VersionLines.letter_of(variant.edition) }.uniq

    # Whether every description the shop is known to have says what each letter stands for.
    def explained?(prepared)
      read = prepared.version_lines_release.to_h
      return read["found"]["explained"] if read["shop_product"] == prepared.shop_product.shopify_product_id && read["found"].to_h.key?("explained")

      texts = sent[[ prepared.id, prepared.shop_product.shopify_product_id ]] or return false
      texts.key?(PRIMARY) && texts.values.all? { |text| text.present? && Shopify::ReleasedLines.explains?(text, letters(prepared)) }
    end

    # { [prepared product, shop's product] => { language => the text its last
    # write sent, nil where the shop did not show it afterwards } }. A
    # write whose answer was lost counts where the shop was read afterwards.
    # A push of released lines names every language that has a description;
    # of any other the English text stands for all of them.
    def sent
      @sent ||= rows.each_with_object({}) do |(prepared, product, name, status, unread, english, before, translations, problems), found|
        texts = found[[ prepared, product ]] ||= {}
        if status == "ok" || !unread
          texts[PRIMARY] = english if english
          before.to_h.each_key { |language| texts[language] = nil unless language == PRIMARY } if name == Shopify::ReleasedLines::STEP
          Array(translations).each { |entry| texts[entry["locale"]] = entry["value"] } if name == Shopify::ReleasedLines::TRANSLATIONS_STEP
        end
        missing(problems).each { |language| texts[language] = nil }
      end
    end

    # The languages a push found without what it sent.
    def missing(problems)
      problems.to_a.select { |problem| problem["code"] == "still_missing" }.filter_map do |problem|
        problem["detail"].to_s[/\A#{Shopify::ReleasedLines::FIELD}: the (\w+) description/, 1] || (PRIMARY if problem["detail"].to_s.start_with?("product.descriptionHtml:"))
      end
    end

    def rows
      ShopPush.written.where(prepared_product_id: products.map(&:id)).joins("CROSS JOIN LATERAL jsonb_array_elements(shop_pushes.steps) WITH ORDINALITY AS entry(step, place)")
              .where("step->>'status' IN ('ok', 'failed')").where("#{SENT} IS NOT NULL OR (step->>'name' = ? AND step->'variables' IS NOT NULL)", Shopify::ReleasedLines::TRANSLATIONS_STEP)
              .order(:id, Arel.sql("place"))
              .pluck(:prepared_product_id, :shopify_product_id, *COLUMNS.map { |sql| Arel.sql(sql) })
    end
  end
end
