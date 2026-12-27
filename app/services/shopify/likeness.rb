module Shopify
  # Whether a product of the shop may be the statue a prepared product is:
  # the studio agrees and one name agrees (#104; docs/SHOPIFY.md, "How the
  # shop is asked"). Pure functions: no request, no database, no model.
  #
  #   Shopify::Likeness.call(product, studio: "ANE Studio", character: "Reze")
  #   # => { "studio" => "ANE Studio", "studio_from" => "vendor", "name" => "Reze", "name_from" => "character",
  #   #      "how" => "contains", "words" => ["reze"], "whole" => true }, or nil
  #
  # It says that two products are alike, never that they are the same: that
  # is a person's word. There is no score and no share of words on purpose.
  # Either every word of one side is on the other, or both are the same
  # letters.
  #
  # The studio agrees when the shop's vendor is ours as written, or when a
  # key of ours (Imports::Names.studio_key) is a key of the shop's vendor or
  # of the studio the shop's title names. A collaboration has the key of
  # each of its parts as well.
  #
  # A name of ours (the prepared character, then the listings') agrees when
  # the first of these holds:
  #
  #   contains    every word of our name is in the shop's whole title
  #   contained   every word of the shop's name is in our name
  #   letters     our name and the shop's are the same letters and digits
  #   written     our name has no Latin letter or digit, and the shop's title has it as written
  #
  # "whole" marks what the rule before #104 accepted: the vendor as written,
  # and every word of the prepared character in the title. What only the
  # rule of today finds is a wider match (ExistingProducts::Match#wider?).
  #
  # COLLABORATION and STUDIO are closed lists: a sign or a word is added
  # only with an example in the spec. The glue words are the successor
  # rule's (Imports::Successors::Titles::GLUE), and so is that rule for them.
  module Likeness
    # What stands between the studios of a collaboration: "HXHENG × CHENG
    # Studio", "HX & LX Studio", "One More x YQY Studio", "PiJi ft. LouLL
    # AroLL Studios", "PiJi feat. LouLL Studio". The letter x only between
    # spaces: "X-Men Studio" is one name.
    COLLABORATION = /\s+x\s+|\s*(?:×|&|\bft\.?(?=\s)|\bfeat\.?(?=\s))\s*/i
    # How the last part of a title names its studio: "by X", "von X".
    STUDIO = /\A(?:by|von)\s+(\S.*)\z/i
    # What parts the franchise from the name in a title: a hyphen or a dash
    # with a space on at least one side.
    SEPARATOR = /\s+[-–—]\s+|(?<=\S)[-–—]\s+|\s+[-–—](?=\S)/

    FROM = { "vendor" => "the shop's vendor", "title" => "named in the shop's title" }.freeze
    NAMES = { "character" => "the character", "listing" => "the supplier's name" }.freeze

    module_function

    # product: what has a title and a vendor (Catalogue::Product). studio:
    # the vendor the plan would write; studios: other spellings we have of
    # it. names: [ [ name, "listing" ], … ] beside the prepared character.
    # What agreed, or nil.
    # keys: the keys of studios worked out before, by their names, which
    # this fills: for a caller that compares many products with one
    # (ExistingProducts#alike). They follow from the names and nothing else.
    def call(product, studio:, character:, studios: [], names: [], keys: {})
      from = studio_from(product, studio, studios, keys) or return nil

      [ [ character, "character" ], *names ].select { |name, _| name?(name) }.uniq(&:first).each do |name, name_from|
        how, agreed = name_agrees(name, product.title)
        next unless how

        return {
          "studio" => from == "vendor" ? product.vendor : title_studio(product.title), "studio_from" => from,
          "name" => name.to_s.squish, "name_from" => name_from, "how" => how, "words" => agreed, "whole" => whole?(product, studio, character)
        }
      end
      nil
    end

    # Whether there is a name to compare: a letter or a digit of any script.
    def name?(name) = name.to_s.match?(/[\p{L}\p{N}]/)

    # What agreed, in words: for the plan's problems, the admin interface
    # and the tasks.
    def sentence(agreed)
      name = "#{NAMES.fetch(agreed['name_from'])} \"#{agreed['name']}\""
      words = "(#{agreed['words'].map { |word| "\"#{word}\"" }.join(', ')})"
      names = case agreed["how"]
      when "contains" then "every word of #{name} is in the shop's title #{words}"
      when "contained" then "every word of the shop's name is in #{name} #{words}"
      when "letters" then "#{name} and the shop's name are the same letters #{words}"
      when "written" then "the shop's title has #{name} as written"
      end
      "Agreed: the studio \"#{agreed['studio']}\" (#{FROM.fetch(agreed['studio_from'])}); #{names}."
    end

    # The studio the last part of a title names, or nil.
    def title_studio(title) = title.to_s.split("|").last.to_s.strip[STUDIO, 1]

    # The name a title carries: its first part without the franchise.
    def title_name(title)
      head = title.to_s.split("|").first.to_s.strip
      (head.split(SEPARATOR, 2)[1].presence || head).strip
    end

    # The keys of these studios: each name's, and of a collaboration that of
    # each part. A part of studio words alone, or of one letter, is no key.
    def studio_keys(names)
      Array(names).compact.flat_map do |name|
        [ Imports::Names.studio_key(name), *studio_parts(name) ]
      end.reject(&:empty?).uniq
    end

    # The keys of the studios a name consists of: one, or those of a collaboration.
    def studio_parts(name)
      name.to_s.split(COLLABORATION).map { |part| (words(part) - Imports::Names::STUDIO_WORDS).join }.select { |key| key.size >= 2 }
    end

    # The same, each list of names worked out once per Hash.
    def keys_of(names, keys) = keys[names] ||= studio_keys(names).freeze

    # Where the shop names our studio: "vendor", "title" or nil.
    def studio_from(product, studio, studios, keys = {})
      return "vendor" if vendor?(product, studio)

      ours = keys_of([ studio, *studios ], keys)
      { "vendor" => product.vendor, "title" => title_studio(product.title) }.each do |from, name|
        return from if keys_of([ name ], keys).intersect?(ours)
      end
      nil
    end

    # [ how, the words that agreed ], or nil.
    def name_agrees(name, title)
      mine = long_words(name)
      shop_name = title_name(title)
      shop_words = name_words(shop_name)
      letters = Imports::Names.compact(name)
      if mine.any? && (mine - words(title)).empty? then [ "contains", mine.uniq ]
      elsif shop_words.any? && (shop_words - words(name)).empty? then [ "contained", shop_words.uniq ]
      elsif letters.present? && letters == Imports::Names.compact(shop_name) then [ "letters", [ letters ] ]
      elsif letters.empty? && written(title).include?(written(name)) then [ "written", [ written(name) ] ]
      end
    end

    def whole?(product, studio, character)
      mine = long_words(character)
      vendor?(product, studio) && mine.any? && (mine - words(product.title)).empty?
    end

    def vendor?(product, studio) = studio.present? && written(product.vendor) == written(studio)

    def words(text) = Imports::Names.slug(text).split("-")
    def long_words(text) = words(text).reject { |word| word.size < 2 }
    # Without the glue words; a name of nothing else, or of single letters
    # ("C.C.", "L"), keeps all its words.
    def name_words(text) = (long_words(text) - Imports::Successors::Titles::GLUE).presence || words(text)
    def written(text) = text.to_s.unicode_normalize(:nfkc).downcase.squish
  end
end
