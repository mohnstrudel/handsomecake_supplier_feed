module Shopify
  # What a push adds to the description the shop has of a product, where a
  # person released the lines that say what its letters stand for (owner,
  # 2026-12-23, #117: "the app shows the finished text per product, and a
  # person releases it. Nothing in the shop changes by itself.";
  # docs/SHOPIFY.md, "The lines of the letters in a description the shop
  # has").
  #
  #   lines = Shopify::ReleasedLines.call(prepared, client: client)   # nil: nobody released any
  #   lines.texts      # => { "en" => "<the shop's text>\n<h4>Versions</h4>…", "de" => … }: what would be written
  #   lines.problems   # what keeps it from writing, as notes
  #
  # The shop's text stays in front, byte for byte, and the block is added
  # behind it, once. Nothing is ever replaced or taken out: a text that has
  # a list of versions, or names a letter in any other way, is left as it
  # is, also where the list is an earlier one of the import's own.
  #
  # A translation in Shopify belongs to the text it translates, by a digest.
  # When that text changes, Shopify keeps the translation and marks it as
  # outdated (Translation.outdated, API 2026-10). So every language the shop
  # has a description in, published or not, is written anew with its own
  # lines right after the English text, or nothing is written at all: where
  # a language's text is outdated already, is one the import has no lines
  # in, or names a letter otherwise, the product is left alone.
  #
  # One release allows one addition per language, by recorded facts and not
  # by what a push looked like (Imports::VersionLineRelease#done): once the
  # app sent the block for a language, also where the answer was lost, or a
  # reading saw it there, that language gets it again only after a new
  # release. Whoever takes the lines out in Shopify keeps them out.
  #
  # It sends queries only, and writes down what it found beside the release.
  # Shopify::Push writes what it says, and only on a dry run a person confirmed.
  class ReleasedLines
    STEP = "version_lines".freeze
    TRANSLATIONS_STEP = "version_lines_translations".freeze
    # What a draft lacks while the lines are not written (Push#unverified).
    FIELD = "version_lines".freeze
    PRIMARY = "en".freeze
    KEY = "body_html".freeze

    DESCRIPTION = <<~GRAPHQL.freeze
      query PushDescription($id: ID!) { product(id: $id) { descriptionHtml } }
    GRAPHQL
    TRANSLATION = <<~GRAPHQL.freeze
      query PushDescriptionTranslation($id: ID!, $locale: String!) { product(id: $id) { translations(locale: $locale) { key value outdated } } }
    GRAPHQL
    # The text a translation is registered against, with its digest: both of one answer.
    CONTENT = <<~GRAPHQL.freeze
      query PushDescriptionContent($id: ID!) { translatableResource(resourceId: $id) { translatableContent { key value digest } } }
    GRAPHQL

    # texts: { language => the whole text to write }, empty where nothing is
    # to be written. added: { language => its lines }, before: { language =>
    # the text the shop had }, both of the languages in texts. now: the
    # English text the shop has. lacking: whether released lines are not in
    # the shop and were never seen there, whatever a push could do about it.
    # lapsed: whether the release holds no longer.
    Result = Data.define(:texts, :added, :before, :problems, :now, :lacking, :lapsed) do
      def initialize(texts: {}, added: {}, before: {}, now: nil, lacking: false, lapsed: false, **rest) = super

      def pending? = texts.any?
      def lacking? = pending? || lacking
      def lapsed? = lapsed
      def without_texts(*more) = with(texts: {}, added: {}, before: {}, problems: problems + more)
      def english = texts[PRIMARY]
      def translations = texts.except(PRIMARY)
      # What the step of the English text keeps: its lines, and which text each language had.
      def about = { "added" => added.slice(PRIMARY), "before" => before.transform_values { |text| ReleasedLines.fingerprint(text) } }
    end

    Text = Data.define(:value, :outdated)

    # Tags that begin or end a line of what a reader sees.
    BREAKS = %r{</?(?:p|div|section|article|br|hr|h[1-6]|ul|ol|li|dl|dt|dd|table|thead|tbody|tr|td|th|blockquote|pre)\b[^>]*>}i
    HEADINGS = "h1, h2, h3, h4, h5, h6".freeze
    # Cells of a table and of a definition list: "Edition" there is the name of a specification.
    CELLS = "td, th, dt, dd".freeze
    PLURAL = "versions|versionen|variants|varianten|variantes|editions|éditions".freeze
    # A line that is the heading of a list of versions, whoever wrote it:
    # one word alone, or up to four of which one is the plural ("Available Versions").
    LISTED = /\A(?:#{PLURAL}|version|variante?|edition|édition)\s*[:：]?\z/i
    LISTS = /\A(?=.*(?<![[:alnum:]])(?:#{PLURAL})(?![[:alnum:]]))\S+(?:\s+\S+){0,3}\z/i
    WORDS = "version|ver|variante?|type?|option|edition|édition|style|ausführung|modell?|modèle|set".freeze
    # What a line that begins with the article "A" ends in: "A Dragon Ball statue".
    THING = /\s(?:statue|figure|figurine|bust|diorama|sculpture)\z/i
    AND = "&|\\+|/|and|or|und|oder|et|ou".freeze
    BULLET = "[•·▪◦*‣►▶→✔✓#–—-]".freeze
    # "30 (A) x 20 (B) x 10 (C)": the letters of a size, not of versions.
    SIZE = /\d+(?:[.,]\d+)?\s*(?:cm|mm|in|inch|inches|")?\s*\([A-Z]\)/
    SIZES = /#{SIZE}(?:\s*[x×*]\s*#{SIZE})+/

    class << self
      # nil where nobody released anything: the shop is then not asked.
      def call(prepared, client:, references: References.latest)
        release = Imports::VersionLineRelease.new(prepared)
        new(prepared, release, client, references).call if release.released? && prepared.shop_product
      end

      # The texts a push would write or wrote, by language: what a confirmed
      # dry run is held against.
      def texts_of(push)
        push.steps.each_with_object({}) do |step, texts|
          case step["name"]
          when STEP then texts[PRIMARY] = step.dig("variables", "product", "descriptionHtml")
          when TRANSLATIONS_STEP then Array(step.dig("variables", "translations")).each { |entry| texts[entry["locale"]] = entry["value"] }
          end
        end.compact
      end

      def fingerprint(text) = Digest::SHA256.hexdigest(text.to_s)

      # What a reader sees of a text, line by line, whatever the HTML around it.
      def visible(html)
        Nokogiri::HTML5.fragment(html.to_s.gsub(BREAKS, "\n")).text.split("\n").map(&:squish).reject(&:empty?)
      end

      # Whether the text has the block with exactly these lines, also where
      # Shopify wrote its HTML anew on saving.
      def block?(html, language, lines) = !block_in(html, language, lines).nil?

      def block_in(html, language, lines)
        heading = Imports::DescriptionHtml.versions_heading(language)
        wanted = Imports::DescriptionHtml.version_texts(lines)
        Nokogiri::HTML5.fragment(html.to_s).css(HEADINGS).detect do |node|
          list = node.next_element
          node.text.squish == heading && list&.name == "ul" && list.element_children.map { |item| item.text.squish } == wanted
        end
      end

      # The letters a reader of the text finds explained, and whether these are.
      def letters_explained(html) = visible(html).filter_map { |line| line[/\A([A-Z]): \S/, 1] }.uniq.sort
      def explains?(html, letters) = (letters - letters_explained(html)).empty?

      # Whether the text names one of the labels, or lists versions, in any
      # form: in doubt it does, and is left alone (each form has its example
      # in the spec).
      def names?(html, labels)
        lines = visible(html).map { |line| line.gsub(SIZES, " ").squish }
        return true if lines.any? { |line| line.match?(LISTS) } || headed?(html)

        own = own_texts(html)
        labels.any? do |label|
          next lines.any? { |line| named(label).any? { |pattern| line.match?(pattern) } } unless label.match?(/\A[A-Z]\z/)

          own.any? { |text| text.match?(/\A[(\[]?#{label}[)\]]?[:：.]?\z/) } || lines.any? { |line| lettered(label).any? { |pattern| line.match?(pattern) } } || begins?(lines, label, labels)
        end
      end

      # { language => "sent" }: the languages whose text the app sent before
      # any release, with the creation or a completion, had exactly these
      # lines at its end. What the release starts from.
      def sent_before(prepared, lines)
        texts = {}
        prepared.shop_pushes.written.where(shopify_product_id: prepared.shop_product.shopify_product_id).order(:id).each do |push|
          push.steps.select { |step| %w[ok failed].include?(step["status"]) && [ STEP, TRANSLATIONS_STEP ].exclude?(step["name"]) }.each do |step|
            english = step["variables"].to_h.values_at("input", "product").grep(Hash).filter_map { |input| input["descriptionHtml"] }.first
            texts[PRIMARY] = english if english
            Array(step.dig("variables", "translations")).each { |entry| texts[entry["locale"]] = entry["value"] if entry["key"] == KEY }
          end
        end
        texts.select { |language, text| lines.key?(language) && block?(text, language, lines[language]) }.transform_values { "sent" }
      end

      private

      # "Version" or "Edition" as a line of its own, but in a cell.
      def headed?(html)
        found = Nokogiri::HTML5.fragment(html.to_s)
        found.css(CELLS).each(&:remove)
        visible(found.to_html).any? { |line| line.match?(LISTED) }
      end

      # What each element of the text says as a whole: "<strong>A</strong> Kim" has an "A".
      def own_texts(html) = Nokogiri::HTML5.fragment(html.to_s).css("*").map { |node| node.text.squish }.select { |text| text.size.between?(1, 4) }

      # "B Yoo" begins a line of its own: no sentence does. "A Kim" may be
      # one ("A statue of resin"): it names where another letter begins a
      # line too, or where the line is short and is no sentence. "A Dragon
      # Ball statue" is one where the product has other letters: a list of
      # versions would have a line for those too.
      def begins?(lines, label, labels)
        own = lines.select { |line| line.match?(/\A(?:#{BULLET}\s*)*#{label}\s+\S/) }
        return own.any? unless label == "A"

        others = (labels - [ label ]).grep(/\A[A-Z]\z/)
        own.any? { |line| line.split.size <= 4 && line.match?(/\bA\s+\p{Lu}/) && !line.match?(/[.!?]\z/) && !(others.any? && line.match?(THING)) } ||
          (own.any? && others.any? { |other| begins?(lines, other, labels - [ label ]) })
      end

      def named(label)
        name = Regexp.escape(label)
        [ /\A(?:#{BULLET}\s*)*#{name}\s*(?:[:：=|→►>\-–—]|\z)/i, /\b#{name}\s*[:：=]/i ]
      end

      def lettered(name)
        [
          # "A: …", "(A) …", "• A - …", "A→ …", "A", but not "A-grade paint".
          /\A(?:#{BULLET}\s*)*[(\[]?#{name}[)\]]?(?!-\p{Ll})\s*(?:[:：=.,|\/→►>\-–—]|\z)/, /\A(?:#{BULLET}\s*)*[(\[]?#{name}[)\]]/i,
          /(?<![[:alnum:]])#{name}\s*[:：=→►]/, /[(\[]#{name}[)\]]/, /\s[-–—]\s*#{name}\z/,
          /(?<![[:alnum:]])(?i:#{WORDS})s?\.?\s*[:：]?\s*["“'„«]?#{name}(?![[:alnum:]])(?!-\p{Ll})/,
          # "A version", "B Version"; "A version of the tale" begins a sentence.
          /(?<![[:alnum:]])#{name}[\s-]+(?i:#{WORDS})\b(?!\s+(?:of|von|de)\b)/,
          # "A & B", "A/B".
          /(?<![[:alnum:]])#{name}\s*(?:#{AND})\s*[A-Z](?![[:alnum:]])/, /(?<![[:alnum:]])[A-Z]\s*(?:#{AND})\s*#{name}(?![[:alnum:]])/
        ]
      end
    end

    def initialize(prepared, release, client, references)
      @prepared = prepared
      @release = release
      @client = client
      @references = references
      @problems = []
    end

    def call
      holds = @release.holds?
      lapsed unless holds
      english = read_description
      # Without a text there is nothing to add to: the completion puts the
      # prepared description there, as for every product, lines included.
      return found(complete: false, letters: [], lacking: false, lapsed: !holds) if Completion.empty_text?(english)

      others = translated
      @release.seen!(there = blocks_there(english, others))
      found(
        **(holds ? of_texts(english, others) : {}), now: english, lapsed: !holds, complete: there.size == own(others).size + 1,
        letters: [ english, *own(others).values.map { |texts| texts.first.value } ].map { |text| self.class.letters_explained(text) }.reduce(:&),
        lacking: ([ PRIMARY, *own(others).keys ] - there).any? { |language| @release.done[language] != Imports::VersionLineRelease::THERE }
      )
    end

    # What the shop has now, for a last look before the write and the look
    # after it: { language => Text }, nil for a language it has none in.
    def self.now_in_shop(prepared, languages, client:, references: References.latest) = new(prepared, nil, client, references).now(languages)

    def now(languages)
      languages.index_with { |language| language == PRIMARY ? Text.new(value: read_description, outdated: false) : translation(language).first }
    end

    private

    def id = @prepared.shop_product.shopify_product_id
    # As they were released: where the release holds, those there are now.
    def lines(language) = @release.released_lines.fetch(language)
    def labels = lines(PRIMARY).map(&:first)
    def names?(text) = self.class.names?(text, labels)
    def language_name(locale) = PreparedVersionLine::LANGUAGES.fetch(locale) { locale == PRIMARY ? "English" : locale }

    # The other languages the app has lines in.
    def own(others) = others.slice(*@release.released_lines.keys)

    def blocks_there(english, others)
      { PRIMARY => english, **own(others).transform_values { |texts| texts.first.value } }.select { |language, text| self.class.block?(text, language, lines(language)) }.keys
    end

    # The result, and beside the release what the page and the filter say of it.
    def found(complete:, letters:, lacking:, lapsed:, texts: {}, now: nil)
      @release.found!(letters: letters, complete: complete, lacking: lacking, problems: @problems.map { |problem| problem.to_h.stringify_keys.slice("code", "detail") })
      Result.new(
        texts: texts.to_h { |language, text| [ language, with_lines(text, language) ] }, added: texts.to_h { |language, _| [ language, lines(language) ] },
        before: texts, problems: @problems, now: now, lacking: lacking, lapsed: lapsed
      )
    end

    # Nothing is added under a release that does not hold; whether the shop
    # has the lines is still read there.
    def lapsed
      why = if !@release.same_product? then "The product was linked to another product of the shop after they were released."
      elsif @release.same? then @release.refusal
      else "They changed after they were released."
      end
      note("version_lines_release_outdated", "The released lines of the letters are not added: #{why}")
    end

    # { texts: { language => the shop's text the block goes behind } }.
    def of_texts(english, others)
      return left("The shop's main language is #{@references.primary_locale || 'not known'}, and the lines are English.") unless @references.primary_locale == PRIMARY
      return left("the shop's English description is not empty, but no word of it can be read (\"#{english.squish.truncate(40)}\").") if self.class.visible(english).empty?
      return { texts: behind(english, others) } if self.class.block?(english, PRIMARY, lines(PRIMARY))

      # The English text gets nothing: a language that was left behind it is a person's work.
      if @release.done.key?(PRIMARY) || names?(english)
        gone = own(others).select { |language, texts| @release.done.key?(language) && !self.class.block?(texts.first.value, language, lines(language)) }.keys
        names?(english) ? in_shop(PRIMARY) : removed([ PRIMARY, *gone ])
        own(others).except(*gone).each { |locale, texts| outdated(locale) if texts.first.outdated && !names?(texts.first.value) }
        return {}
      end

      refusal = others.lazy.filter_map { |locale, texts| refusal_of(locale, texts) }.first
      refusal ||= ("The end of the shop's English text is not closed, so nothing can be added behind it." unless fits?(english, PRIMARY))
      return left(refusal) if refusal

      { texts: { PRIMARY => english, **others.transform_values { |texts| texts.first.value } } }
    end

    def left(why)
      note("version_lines_not_added", "The lines of the letters are not added: #{why}")
      {}
    end

    def in_shop(locale)
      note("version_lines_in_shop", "The shop's #{language_name(locale)} description lists versions or names a letter already: it is left as it is, and no line is added to any language.")
    end

    def removed(languages)
      names = languages.map { |language| language_name(language) }.to_sentence
      note("version_lines_removed", "The app sent the lines of the letters before, and the shop's #{names} #{languages.one? ? 'description does' : 'descriptions do'} not have them: somebody took them out, or the shop did not keep them. " \
                                    "They are not added again: take the release back and release them anew.")
    end

    def outdated(locale)
      note("version_lines_not_added", "The lines of the letters cannot be added to the #{language_name(locale)} description: it belongs to an earlier English one. " \
                                      "Bring it up to date in Shopify, with these lines: #{Imports::DescriptionHtml.version_texts(lines(locale)).join('; ')}")
    end

    def note(code, detail) = @problems << ProductPlan::Problem.new(code: code, detail: detail, blocks: false)

    def read_description
      product = @client.query(DESCRIPTION, { "id" => id }).data["product"]
      raise Error, "The shop's answer for #{id} has no description: it was not read." unless product.nil? || product.key?("descriptionHtml")

      product.to_h["descriptionHtml"].to_s
    end

    # { locale => [Text, …] } of every language but the main one the shop
    # has a description in, published or not: a language nobody sees now
    # must not come back with an outdated text either.
    def translated
      @references.other_locales.to_h { |locale| [ locale, translation(locale) ] }.reject { |_, found| found.empty? }
    end

    def translation(locale)
      product = @client.query(TRANSLATION, { "id" => id, "locale" => locale }).data["product"].to_h
      product["translations"].to_a.select { |entry| entry["key"] == KEY && entry["value"].present? }.map do |entry|
        raise Error, "The shop's answer for #{id} does not say whether its #{locale} text is outdated: it was not read." unless entry.key?("outdated")

        Text.new(value: entry["value"], outdated: entry["outdated"] != false)
      end
    end

    # Why a language keeps the English text from being changed; nil where
    # its text can be written with it.
    def refusal_of(locale, found)
      name = language_name(locale)
      text = found.first
      return "the shop has the description in \"#{locale}\" too, and the app has no lines in it. That text would be outdated." unless @release.released_lines.key?(locale)
      return "the shop has more than one #{name} text of the description." unless found.one?
      return "the shop's #{name} text is outdated already: it belongs to an earlier English one. Bring it up to date in Shopify first." if text.outdated
      return nil if self.class.block?(text.value, locale, lines(locale))
      return "the app sent the lines to the shop's #{name} text before, and it does not have them. Take the release back and release them anew." if @release.done.key?(locale)
      return "the shop's #{name} text lists versions or names a letter already, and its English one does not." if names?(text.value)

      "the end of the shop's #{name} text is not closed, so nothing can be added behind it." unless fits?(text.value, locale)
    end

    # The English text has the lines: what the other languages still get. A
    # language without them gets them once, where its text is known to be of
    # the English one: it is not outdated, or it is, since a write of ours
    # changed the English text, and neither was changed since. One that has
    # them is registered again only where that write left it outdated.
    def behind(english, others)
      gone = []
      texts = own(others).filter_map do |locale, all|
        text = all.first
        there = self.class.block?(text.value, locale, lines(locale))
        if !there && @release.done.key?(locale)
          gone << locale
          next
        end

        [ locale, text.value ] if there ? text.outdated && left_behind?(locale, text, english) : late?(locale, all, english)
      end
      removed(gone) if gone.any?
      texts.to_h
    end

    def late?(locale, all, english)
      text = all.first
      name = language_name(locale)
      if names?(text.value)
        note("version_lines_in_shop", "The shop's #{name} description lists versions or names a letter already: it is left as it is.")
      elsif !all.one?
        note("version_lines_not_added", "The lines of the letters are not added: the shop has more than one #{name} text of the description.")
      elsif text.outdated && !left_behind?(locale, text, english)
        outdated(locale)
      elsif !fits?(text.value, locale)
        note("version_lines_not_added", "The lines of the letters are not added: the end of the shop's #{name} text is not closed, so nothing can be added behind it.")
      else
        return true
      end
      false
    end

    # Whether the last write of the lines began from this very text and
    # left the English one as it is now.
    def left_behind?(locale, text, english)
      push = last_write or return false
      step = push.steps.detect { |entry| entry["name"] == STEP }
      sent = self.class.texts_of(push)
      known = [ step.dig("about", "before", locale), (self.class.fingerprint(sent[locale]) if sent[locale]) ].compact
      known.include?(self.class.fingerprint(text.value)) && self.class.visible(sent[PRIMARY]) == self.class.visible(english)
    end

    # The last write that sent the English text with the lines.
    def last_write
      @last_write ||= @prepared.shop_pushes.written.where(shopify_product_id: id).where("steps @> ?", [ { name: STEP, operation: Document.name(Mutations::UPDATE_PRODUCT) } ].to_json).order(:id).last
    end

    def with_lines(text, language)
      return text if self.class.block?(text, language, lines(language))

      "#{text}\n#{Imports::DescriptionHtml.versions_block(lines(language), language: language)}"
    end

    # Whether the block behind the text stands for itself and is the last
    # thing a reader sees, as a browser reads it: not inside a tag or a
    # comment the text leaves open, nor in front of a table it does not close.
    def fits?(text, language)
      whole = with_lines(text, language)
      heading = self.class.block_in(whole, language, lines(language)) or return false
      heading.parent.fragment? && heading.next_element.next_element.nil?
    end
  end
end
