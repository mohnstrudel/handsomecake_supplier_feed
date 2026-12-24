module Admin
  # The words of the supplier's options the shop has no entry for, with how
  # many listings use each (#99; docs/IMPORT.md, "Option words without an
  # entry"): what the page "Option words" and the daily report read, from the
  # database alone. It writes nothing, asks nobody and proposes no entry:
  # which word is worth an edition is the owner's to say.
  #
  # Every listing is read afresh, as the step variant_values reads one that
  # holds nothing yet (Imports::VariantProposal, Imports::VariantReading): the
  # scale, the filler words and a supplier's letter are taken off, and what
  # the shop's latest reading has as an edition or a colour is read and not
  # counted. Nor are bare letters and numbers, the supplier's short words for
  # Regular, Deluxe and Exclusive ("DX": an entry of that name would take the
  # place of Deluxe), a value that names a set of the others (the shop's Combo
  # is for it), and the two options code reads together as a tier and a
  # figure (#116).
  #
  # The listing a prepared product is read from counts, once per word; an
  # excluded product does not, it never reaches the shop, nor does one taken in
  # for its stock alone (#51): no edition is ever given to it.
  class OptionWords
    PER_PAGE = 50
    EXAMPLES = 3
    # The two lists: words at least two listings use, and the rest.
    USED = %w[recurring once].freeze
    RECURRING = 2
    # The supplier's abbreviations of editions the shop has, by key.
    KNOWN = Imports::VariantProposal::SCOPE_ABBREVIATIONS.keys.freeze
    # Letters joined: "A/B", "A & B", "A-B".
    LETTERS = /\A[a-z](?:\s*[&+,\/\-–—]\s*[a-z])+\z/i

    # taken_in: when the import took the listing in. in_shop: whether the
    # shop has the product: a new entry changes nothing of it by itself.
    Listing = Data.define(:prepared_id, :product_id, :title, :taken_in, :in_shop)
    # A supplier's variant as Imports::VariantProposal takes one.
    Variant = Data.define(:variant_key, :name, :options, :edition)

    # name: the word as most listings write it. listings: the newest first.
    # spellings: the option values as the supplier wrote them, most used
    # first. editions: { edition its variants have now => listings }.
    Word = Data.define(:key, :name, :listings, :spellings, :editions) do
      def count = listings.size
      def recurring? = count >= RECURRING
      def not_in_shop = listings.count { |listing| !listing.in_shop }
      def examples = listings.first(EXAMPLES)
      def count_before(time) = listings.count { |listing| listing.taken_in < time }
    end

    attr_reader :used, :pagination

    def initialize(params = {}, values: Imports::ShopValues.new)
      used = params.to_h["used"]
      @used = USED.include?(used) ? used : USED.first
      @values = values
    end

    # Without a reading of the shop's entries every word would be one the shop lacks.
    def read? = @values.read?
    def read_at = @values.read_at

    # Every word, the most used first; of equally used ones the one seen last.
    def words
      @words ||= read? ? found.sort_by { |word| [ -word.count, -word.listings.first.taken_in.to_f, word.key ] } : []
    end

    # { list => how many words it has }
    def counts = @counts ||= { "recurring" => words.count(&:recurring?), "once" => words.count { |word| !word.recurring? } }

    # The words of one page of the chosen list.
    def page(number)
      list = words.select { |word| word.recurring? == (@used == "recurring") }
      pages = [ (list.size / PER_PAGE.to_f).ceil, 1 ].max
      number = number.to_i.clamp(1, pages)
      @pagination = { page: number, pages: pages, total: list.size, per_page: PER_PAGE }
      list.drop((number - 1) * PER_PAGE).first(PER_PAGE)
    end

    # The words whose number of listings reached `count` within the period.
    def reached(count, period) = words.select { |word| word.count_before(period.begin) < count && word.count_before(period.end) >= count }

    # What the list's addresses carry of the values it took.
    def query = @used == USED.first ? {} : { "used" => @used }

    private

    # One use of a word: the listing, the word and the value as written, and the variants' editions.
    Use = Data.define(:key, :word, :text, :listing, :editions)
    private_constant :Use

    def found
      variants = variants_by_product
      uses = listings.flat_map { |listing| uses(listing, variants.fetch(listing.product_id, [])) }
      uses.group_by(&:key).map do |key, list|
        Word.new(
          key: key, name: most_used(list.map(&:word)).first, listings: list.map(&:listing).uniq(&:prepared_id), spellings: most_used(list.map(&:text)),
          editions: list.flat_map { |use| use.editions.map { |edition| [ use.listing.prepared_id, edition ] } }.uniq.map(&:last).tally.sort_by { |edition, count| [ -count, edition ] }.to_h
        )
      end
    end

    def uses(listing, variants)
      unread(listing, variants).map do |option, text, word|
        Use.new(key: Shopify::References.key(word), word: word, text: text, listing: listing, editions: editions(variants, option, text))
      end
    end

    # [ [ option, value, word ], ... ]: the values of a listing code does not
    # read, with the word of each. Many listings offer the same values ("A" /
    # "B"): those of one option are read once. Two options are read with
    # the listing's title (Imports::VariantPair), so each listing for itself.
    def unread(listing, variants)
      options = variants.map(&:options)
      @read ||= {}
      return @read[options] if @read.key?(options)

      proposal = Imports::VariantProposal.new(values: @values, listed: variants, prepared: [], title: listing.title)
      found = proposal.word_pair ? [] : proposal.options.flat_map { |option| unread_values(option) }
      @read[options] = found unless proposal.options.many?
      found
    end

    def unread_values(option)
      words = option.values.to_h { |value| [ value.text, Imports::VariantReading.word(value.text) ] }
      option.values.filter_map do |value|
        word = words[value.text]
        next if word.nil? || value.reading.read? || KNOWN.include?(Shopify::References.key(word)) || set?(value.text, word, words)

        [ option.name, value.text, word ]
      end
    end

    # A set of the option's versions: by the step's own words for one, or
    # nothing but letters, or other values of the option, joined.
    def set?(text, word, words)
      return true if text.match?(Imports::VariantProposal::SET) || word.match?(LETTERS)

      parts = word.split(Imports::VariantPair::JOIN).map { |part| Shopify::References.key(part) }.reject(&:blank?)
      return false unless parts.many?

      others = words.except(text).values.compact.map { |other| Shopify::References.key(other) }
      parts.all? { |part| others.include?(part) }
    end

    # The editions the listing's variants with this value have now, whoever gave them.
    def editions(variants, name, text)
      variants.filter_map { |variant| variant.edition if variant.edition.present? && holds?(variant, name, text) }.uniq
    end

    def holds?(variant, name, text)
      Imports::VariantReading.scale(variant.options[name].to_s.squish, @values).last == text
    end

    def most_used(texts) = texts.tally.sort_by { |text, count| [ -count, text ] }.map(&:first)

    # The listings the prepared products are read from, the last taken in first.
    def listings
      PreparedProductSource.where(role: "primary").joins(:prepared_product, :product).merge(PreparedProduct.prepared_for_shop).left_joins(prepared_product: :shop_product)
                           .where.not(prepared_products: { state: "excluded" }).order("prepared_products.created_at DESC", "prepared_products.id DESC")
                           .pluck("prepared_products.id", "products.id", "products.original_title", "prepared_products.created_at", Arel.sql("shop_products.id IS NOT NULL"))
                           .map { |id, product, title, *rest| Listing.new(id, product, title.presence || "Listing #{product}", *rest) }
    end

    # { listing's ID => its variants that have options, in the supplier's order }
    def variants_by_product
      ProductVariant.joins("INNER JOIN prepared_product_sources ON prepared_product_sources.product_id = product_variants.product_id AND prepared_product_sources.role = 'primary'")
                    .joins("LEFT JOIN prepared_variants ON prepared_variants.prepared_product_id = prepared_product_sources.prepared_product_id " \
                           "AND prepared_variants.variant_key = product_variants.variant_key")
                    .where("product_variants.options <> '{}'::jsonb").order("product_variants.product_id", "product_variants.position", "product_variants.id")
                    .pluck("product_variants.product_id", "product_variants.variant_key", "product_variants.name", "product_variants.options", "prepared_variants.edition")
                    .each_with_object({}) { |(product_id, *variant), result| (result[product_id] ||= []) << Variant.new(*variant) }
    end
  end
end
