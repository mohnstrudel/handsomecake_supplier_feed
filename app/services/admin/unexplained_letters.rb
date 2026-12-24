module Admin
  # The products of the shop that have versions named by a letter while the
  # description there, as far as the app knows, does not say what each
  # letter stands for (#117; docs/IMPORT.md, "Products the shop has"): the
  # filter "Letters not explained in the shop" of Shop import. The one
  # reader of it: the rows and the numbers on the tabs take the same IDs.
  #
  # It reads the database and asks nobody. What the shop's description says
  # is known from what the app sent last (ShopPush#steps), and from a dry run
  # that found the shop's text names the letters already. A description
  # nobody but the shop knows is not explained as far as the app can tell.
  class UnexplainedLetters
    LETTERED = Imports::VersionLineEvidence::LETTERED
    SENT = "COALESCE(step->'variables'->'input'->>'descriptionHtml', step->'variables'->'product'->>'descriptionHtml')".freeze

    def self.ids = new.ids

    def ids
      products.reject { |prepared| known?(prepared) || explained?(prepared) }.map(&:id)
    end

    private

    def products
      @products ||= PreparedProduct.prepared_for_shop.joins(:shop_product).where(id: PreparedVariant.active.where("edition ~ ?", LETTERED).select(:prepared_product_id))
                                   .includes(:shop_product, :variants).to_a
                                   .select { |prepared| letters(prepared).any? }
    end

    def letters(prepared) = prepared.active_variants.filter_map { |variant| Imports::VersionLines.letter_of(variant.edition) }.uniq

    # Whether the text that was sent last says what each letter stands for.
    def explained?(prepared)
      text = sent[key(prepared)] or return false
      lines = Shopify::ReleasedLines.visible(text)
      letters(prepared).all? { |letter| lines.any? { |line| line.match?(/\A#{letter}: \S/) } }
    end

    # Whether a reading of the shop found versions in its own text.
    def known?(prepared) = noted.include?(key(prepared))

    def key(prepared) = [ prepared.id, prepared.shop_product.shopify_product_id ]

    # { [prepared product, shop's product] => the last description a write sent }
    def sent
      @sent ||= pushes.written.joins("CROSS JOIN LATERAL jsonb_array_elements(shop_pushes.steps) AS step")
                      .where("step->>'status' = 'ok'").where("#{SENT} IS NOT NULL").order(:id)
                      .pluck(:prepared_product_id, :shopify_product_id, Arel.sql(SENT)).to_h { |prepared, product, text| [ [ prepared, product ], text ] }
    end

    def noted
      @noted ||= pushes.where("problems @> ?", [ { code: "version_lines_in_shop" } ].to_json).pluck(:prepared_product_id, :shopify_product_id).to_set
    end

    def pushes = ShopPush.where(prepared_product_id: products.map(&:id))
  end
end
