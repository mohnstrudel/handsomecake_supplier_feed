module Imports
  # The shop's editions, colours and scales, as the latest reading of its
  # references has them (Shopify::References): the only values a variant's
  # edition, colour and scale may take (owner, 2026-12-14; docs/IMPORT.md,
  # "Variants"). Built from what is stored; it sends nothing.
  #
  #   values = Imports::ShopValues.new
  #   values.names("edition")             # => ["A", "B", "Combo", "Deluxe", "Exclusive", "Regular", …]
  #   values.name("edition", "exclusive")  # => "Exclusive"
  #   values.name("edition", "Maid")       # => nil
  #
  # Which entries are meant is read from the shop's metafield definitions
  # (hsmc_meta.edition, hsmc_meta.color, hsmc_meta.scale), never named in
  # the code. The shop's edition "Ex" is a mistake of the shop's (owner,
  # 2026-12-14): it is never offered or proposed, and "Ex" means
  # "Exclusive".
  class ShopValues
    KINDS = %w[edition color scale].freeze
    # The names code gives by itself, each looked up in the reading before
    # it is used.
    DEFAULT_EDITION = "Regular".freeze
    COMBO_EDITION = "Combo".freeze
    COMBO_COLOR = "Combo (both)".freeze
    # The editions of versions of increasing scope the photos show, by how
    # many there are (owner, 2026-12-15, #79), and of versions that differ
    # in their lighting alone, each with its counterpart.
    DELUXE_EDITION = "Deluxe".freeze
    EXCLUSIVE_EDITION = "Exclusive".freeze
    SCOPE_EDITIONS = [ DELUXE_EDITION, EXCLUSIVE_EDITION ].freeze
    SCOPE_EDITIONS_BY_COUNT = { 2 => [ DEFAULT_EDITION, DELUXE_EDITION ], 3 => [ DEFAULT_EDITION, DELUXE_EDITION, EXCLUSIVE_EDITION ] }.freeze
    WITH_LED = "With LED".freeze
    NO_LED = "No LED".freeze
    LIGHTING = { WITH_LED => NO_LED, NO_LED => WITH_LED }.freeze
    LETTERS = ("A".."Z").to_a.freeze
    # Other spellings suppliers use for an edition the shop has, by key
    # (Shopify::References.key): "EX" is always "Exclusive" (owner,
    # 2026-12-14).
    EDITION_SPELLINGS = { "standard" => "Regular", "normal" => "Regular", "ex" => "Exclusive" }.freeze
    # Entries that are never offered or proposed, by key.
    NEVER = { "edition" => %w[ex] }.freeze
    SCALE = /\A1:(\d+)\z/

    def initialize(references = Shopify::References.latest)
      @references = references
    end

    # The names of the entries of a kind, each once, sorted: scales of the
    # form 1:N by their denominator first, the others (POP, S, …) after them.
    def names(kind)
      @names ||= {}
      @names[kind] ||= begin
        list = entries(kind).map(&:name)
        kind == "scale" ? list.sort_by { |name| scale_order(name) } : list.sort_by { |name| [ name.downcase, name ] }
      end
    end

    # The entry's own name for a text that names it, or nil: the one exact
    # match (Shopify::References#entry), however the text is spaced,
    # punctuated or cased. Looked up once per text: the reading an instance
    # has does not change, and a listing's values repeat in every scale.
    def name(kind, text)
      known = (@found ||= {})[kind] ||= {}
      known.fetch(text) { known[text] = look_up(kind, text) }
    end

    # What Imports::VariantReading.scale read in a text against these
    # entries, kept like the names above.
    def scale_read(text) = (@scales_read ||= {}).fetch(text) { @scales_read[text] = yield.freeze }

    def name?(kind, text) = name(kind, text).present?

    # A reading exists and names at least one edition.
    def read? = names("edition").any?
    def read_at = @references.read_at

    # A scale of the shop that is not 1:N (POP, S, S plus): no title names
    # it, a SKU writes it as its slug.
    def self.ratio?(scale) = scale.to_s.match?(SCALE)

    private

    def look_up(kind, text)
      key = (@keys ||= {})[text] ||= Shopify::References.key(text)
      return nil if key.blank?

      text, key = EDITION_SPELLINGS.fetch(key).then { |name| [ name, Shopify::References.key(name) ] } if kind == "edition" && EDITION_SPELLINGS.key?(key)
      type = type(kind) or return nil
      return nil unless @references.key?(type, key)

      row = @references.entry(type, text)
      row.name if row && !never?(kind, row)
    end

    def entries(kind)
      type = type(kind) or return []
      @references.entries(type).reject { |row| never?(kind, row) }.uniq(&:name_key)
    end

    # The type of the entries the shop's metafield of that kind points to,
    # where it is a list of entries.
    def type(kind)
      definition = @references.definition(kind)
      definition.data["points_to"] if definition && definition.data["type"] == "list.metaobject_reference"
    end

    def never?(kind, row) = NEVER.fetch(kind, []).include?(row.name_key)

    def scale_order(name)
      denominator = name[SCALE, 1]
      denominator ? [ 0, denominator.to_i, name ] : [ 1, 0, name.downcase ]
    end
  end
end
