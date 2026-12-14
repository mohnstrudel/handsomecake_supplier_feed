module Imports
  # Gives the variants of a prepared product their SKUs (Imports::Sku) and
  # keeps them unique.
  #
  # Edition, colour and scale are part of a SKU only where the variants of
  # the product differ in them (owner, 2026-12-09): a product with one
  # variant is "studio-character", one offered in two scales adds the scale
  # and nothing else. A variant the supplier withdrew still counts, so that a
  # SKU does not change because another variant is gone; a variant that was
  # never offered (excluded) does not.
  #
  # A SKU that another prepared product already has means one of two things:
  # another statue of the same character by the same studio, or the same
  # statue listed twice. If this product has a theme, the theme tells them
  # apart and goes into the SKU. If not, a person has to look: the product is
  # reported as a possible duplicate, and its SKU is proposed with a number
  # ("studio-character-2.0"; owner, 2026-12-09), which holds once the person
  # has said that it is another statue.
  #
  # The title carries the number the SKU got ("Character 2.0"; owner,
  # 2026-12-09), as it carries the theme.
  #
  # A product of the shop a person said is another statue
  # (Imports::Decisions#declare_other_statue) takes its SKUs in the same way,
  # and its title: a product that would have that whole title is numbered too.
  # There the person has said already what a possible duplicate asks, so a
  # number that only follows from it is a note. A collision with another
  # prepared product stays a possible duplicate.
  #
  # A SKU a person set is left alone.
  class SkuAssignment
    # sequel: the number the SKUs got (2 for "2.0"), which the title
    # carries as well; nil where there is none.
    Result = Data.define(:review, :notes, :theme_used, :sequel)
    DISTINCTIONS = %w[color edition scale].freeze
    # "2.0" for the second statue of a character by a studio, "3.0" for the third.
    SEQUELS = (2..99)

    def self.call(prepared, title: nil) = new(prepared, title: title).call

    # title: ->(theme:, sequel:) the title the product would have with that
    # theme and number. Given, a product of the shop a person said is
    # another statue takes its title as it takes its SKUs.
    def initialize(prepared, title: nil)
      @prepared = prepared
      @title = title
    end

    def call
      active, inactive = @prepared.variants.partition(&:active?)
      offered = @prepared.variants.reject(&:excluded?)
      @differing = DISTINCTIONS.select { |name| offered.map { |variant| variant[name].presence }.uniq.size > 1 }
      free = active.reject { |variant| variant.locked?("sku") }
      wanted = build(free, theme: nil)
      theme = @prepared.theme.presence if taken(wanted.values).any? || titled(theme: nil).any?
      wanted = build(free, theme: theme) if theme

      review = []
      notes = []
      notes << Reason.new(code: "theme_in_sku", detail: "\"#{@prepared.theme}\" tells this statue apart from another of the same character.") if theme
      conflicts = taken(wanted.values)
      duplicates = wanted.select { |_variant, sku| sku && conflicts.key?(sku.downcase) }
      same_title = titled(theme: theme)
      sequel = nil
      if duplicates.any? || same_title.any?
        holders = duplicates.values.uniq.to_h { |sku| [ sku, conflicts.fetch(sku.downcase) ] }
        numbered, skipped, number = numbered(free, theme)
        if numbered
          wanted = numbered
          duplicates = {}
          sequel = number
          proposed = wanted.values.compact.uniq
          # What makes it a possible duplicate: another prepared product
          # with the SKU, or failing that with a number on the way.
          doubtful = holders.values.any?(PreparedVariant) ? holders : holders.merge(skipped)
          if doubtful.values.any?(PreparedVariant)
            # The same statue listed twice, or another statue of the
            # character: a person says which. For the second case the SKU
            # is there already.
            review << Reason.new(code: "possible_duplicate", detail: "The SKU is already in use: #{in_use(doubtful).join(', ')}. If this is another statue of the character, finish the review: its SKU is proposed as #{proposed.join(', ')}. If it is the same statue, exclude this product.")
          else
            notes << numbered_note(doubtful, same_title, proposed, number)
          end
        else
          used = holders.any? ? "The SKU is already in use: #{in_use(holders).join(', ')}" : "The title is that of another statue"
          review << Reason.new(code: "sku_incomplete", detail: "#{used}, and so is every numbered one up to #{SEQUELS.last}.0.")
        end
      end

      counts = (wanted.values.compact + (active - free).filter_map(&:sku)).map(&:downcase).tally
      shared = wanted.select { |_variant, sku| sku && counts[sku.downcase] > 1 }
      missing = wanted.select { |_variant, sku| sku.nil? }
      review << Reason.new(code: "sku_not_unique", detail: "Several variants would share #{shared.values.uniq.join(', ')}.") if shared.any?
      review << Reason.new(code: "sku_incomplete", detail: incomplete(missing.keys)) if missing.any?

      assign(free, wanted.reject { |variant, _sku| duplicates.key?(variant) || shared.key?(variant) }, inactive)
      Result.new(review: review, notes: notes, theme_used: theme.present?, sequel: sequel)
    end

    private

    def build(variants, theme:, sequel: nil)
      variants.index_with do |variant|
        # Among editions, a variant without one is not known, not plain.
        next nil if edition_missing?(variant)

        Sku.build(
          studio: @prepared.studio, character: @prepared.character, theme: theme, sequel: sequel, shop_scales: shop_scales,
          **@differing.to_h { |name| [ name.to_sym, variant[name] ] }
        )
      end
    end

    # The shop's scales that are not 1:N, read only where a variant has such
    # a scale (Steps::BuildIdentity names them in its input then).
    def shop_scales
      @shop_scales ||= @prepared.variants.any? { |variant| variant.scale.present? && !ShopValues.ratio?(variant.scale) } ? ShopValues.new.names("scale").reject { |name| ShopValues.ratio?(name) } : []
    end

    def edition_missing?(variant) = @differing.include?("edition") && variant.edition.blank?

    # The first number whose SKUs and title nobody has, and who had the SKUs
    # of the numbers before it: [ { variant => sku }, { sku => holder }, number ].
    def numbered(free, theme)
      skipped = {}
      SEQUELS.each do |number|
        skus = build(free, theme: theme, sequel: number)
        holders = taken(skus.values)
        return [ skus, skipped, number ] if holders.empty? && titled(theme: theme, sequel: number).empty?

        skipped.merge!(holders)
      end
      [ nil, skipped, nil ]
    end

    # The products of the shop a person said are other statues that have
    # the title this product would have. Two statues are not told apart by
    # a SKU alone: the shop's older products have SKUs of another form, and
    # the title is what a customer reads.
    def titled(theme:, sequel: nil)
      return [] unless @title

      title = @title.call(theme: theme, sequel: sequel).to_s.squish
      title.empty? ? [] : @prepared.other_statues.select { |other| other.title.to_s.squish.casecmp?(title) }
    end

    # { sku in lower case => the other prepared product's variant, or the
    # product of the shop a person said is another statue }
    def taken(skus) = taken_in_shop(skus).merge(taken_elsewhere(skus))

    # { sku in lower case => the other product's variant }
    def taken_elsewhere(skus)
      skus = skus.compact.map(&:downcase).uniq
      return {} if skus.empty?

      PreparedVariant.where("lower(sku) IN (?)", skus).where.not(prepared_product_id: @prepared.id).index_by { |variant| variant.sku.downcase }
    end

    # { sku in lower case => the OtherStatue whose product of the shop has it }
    def taken_in_shop(skus)
      @in_shop ||= @prepared.other_statues.flat_map { |other| other.skus.map { |sku| [ sku.downcase, other ] } }.to_h
      skus.compact.map(&:downcase).uniq.filter_map { |sku| [ sku, @in_shop[sku] ] if @in_shop.key?(sku) }.to_h
    end

    def in_use(holders)
      holders.map do |sku, holder|
        "#{sku} (#{holder.is_a?(PreparedVariant) ? "prepared product #{holder.prepared_product_id}" : "the shop's product #{holder.number}, another statue"})"
      end
    end

    def numbered_note(holders, same_title, proposed, number)
      if holders.empty?
        products = same_title.map(&:number).uniq
        return Reason.new(
          code: "number_in_sku",
          detail: "The shop's #{'product'.pluralize(products.size)} #{products.join(', ')}, which a person said #{products.one? ? 'is another statue' : 'are other statues'}, " \
                  "#{products.one? ? 'has' : 'have'} this product's title: this product is numbered #{number}.0#{" (#{proposed.join(', ')})" if proposed.any?}."
        )
      end

      products = holders.values.map(&:number).uniq
      skus = holders.keys
      Reason.new(
        code: "number_in_sku",
        detail: "#{skus.join(', ')} #{skus.one? ? 'is a SKU' : 'are SKUs'} of the shop's #{'product'.pluralize(products.size)} #{products.join(', ')}, " \
                "which a person said #{products.one? ? 'is another statue' : 'are other statues'}: this product's SKU is numbered (#{proposed.join(', ')})."
      )
    end

    def incomplete(variants)
      missing = []
      missing << "the studio" if Names.slug(@prepared.studio).empty?
      missing << "the character" if Names.slug(@prepared.character).empty?
      unknown = variants.select { |variant| edition_missing?(variant) }
      missing << "the edition of #{unknown.map(&:name).join(', ')}" if unknown.any?
      # What is left: a value no SKU can name, such as a scale of 1:4.5.
      missing << "an edition and a scale that a SKU can name" if missing.empty?
      "No SKU without #{missing.to_sentence}."
    end

    def assign(free, skus, inactive)
      PreparedVariant.transaction(requires_new: true) do
        # Cleared first: two variants may be about to exchange their SKUs.
        clear = (free + inactive.reject { |variant| variant.locked?("sku") }).select(&:sku)
        PreparedVariant.where(id: clear.map(&:id)).update_all(sku: nil) if clear.any?
        # The rows now are what the database holds: a SKU that is assigned
        # again unchanged must be written again.
        clear.each do |variant|
          variant.sku = nil
          variant.clear_attribute_changes([ :sku ])
        end

        (free + inactive).each do |variant|
          next if variant.locked?("sku")

          variant.prepare("derived", sku: skus[variant])
          variant.save!
        end
      end
    end
  end
end
