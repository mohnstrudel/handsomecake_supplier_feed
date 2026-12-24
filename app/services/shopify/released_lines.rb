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
  # It sends queries only. Shopify::Push writes what it says, and only on a
  # dry run a person confirmed.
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
    # the text the shop had }, both of the languages in texts.
    Result = Data.define(:texts, :added, :before, :problems) do
      def pending? = texts.any?
      def without_texts(*more) = with(texts: {}, added: {}, before: {}, problems: problems + more)
      def english = texts[PRIMARY]
      def translations = texts.except(PRIMARY)
      # What the step keeps: which lines, and which text each language had.
      def about = { "added" => added, "before" => before.transform_values { |text| ReleasedLines.fingerprint(text) } }
    end

    Text = Data.define(:value, :outdated)

    # Tags that begin or end a line of what a reader sees.
    BREAKS = %r{</?(?:p|div|section|article|br|hr|h[1-6]|ul|ol|li|dl|dt|dd|table|thead|tbody|tr|td|th|blockquote|pre)\b[^>]*>}i
    HEADINGS = "h1, h2, h3, h4, h5, h6".freeze
    # A line that is the heading of a list of versions, whoever wrote it.
    LISTED = /\A(?:versions?|versionen|variants?|varianten?|variantes?|editions?|éditions?)\s*[:：]?\z/i
    WORDS = "version|ver|variante?|type?|option|edition|édition|style|ausführung|modell?|modèle".freeze

    class << self
      # nil where nobody released anything: the shop is then not asked.
      def call(prepared, client:, references: References.new)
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

      # Whether the text names one of the labels, or lists versions, in any
      # form: in doubt it does, and is left alone.
      def names?(html, labels)
        lines = visible(html)
        lines.any? { |line| line.match?(LISTED) } || labels.any? { |label| lines.any? { |line| patterns(label).any? { |pattern| line.match?(pattern) } } }
      end

      private

      def patterns(label)
        name = Regexp.escape(label)
        return [ /\A#{name}\s*(?:[:：=|\-–—]|\z)/i, /\b#{name}\s*[:：=]/i ] unless label.match?(/\A[A-Z]\z/)

        [
          /\A[(\[]?#{name}[)\]]?\s*(?:[:：=.,|\-–—]|\z)/, /\A[(\[]?#{name}[)\]]/, /(?<![[:alnum:]])#{name}\s*[:：=]/, /[(\[]#{name}[)\]]/,
          /(?<![[:alnum:]])(?i:#{WORDS})s?\.?\s*[:：]?\s*["“'„«]?#{name}(?![[:alnum:]])/,
          # "A version of …" begins a sentence; "A Version" and "B version" name one.
          label == "A" ? /(?<![[:alnum:]])A[\s-]+(?:Version|Variante?|Type|Option|Edition|Style)\b/ : /(?<![[:alnum:]])#{name}[\s-]+(?i:#{WORDS})\b/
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
      return nothing("version_lines_release_outdated", outdated_release) unless @release.holds?

      english = read_description
      # Without a text there is nothing to add to: the completion puts the
      # prepared description there, as for every product, lines included.
      return nothing if self.class.visible(english).empty?
      return left("The shop's main language is #{@references.primary_locale || 'not known'}, and the lines are English.") unless @references.primary_locale == PRIMARY

      there = self.class.block?(english, PRIMARY, lines(PRIMARY))
      return in_shop(PRIMARY) if !there && names?(english)
      return left("The app added them before, and they are not in the shop any more: somebody took them out. To add them again, take the release back and release them anew.") if !there && removed?

      texts = there ? {} : { PRIMARY => english }
      others = translated
      refusal = others.lazy.filter_map { |locale, found| there ? nil : refusal_of(locale, found) }.first
      refusal ||= ("The end of the shop's English text is not closed, so nothing can be added behind it." if !there && !fits?(english, PRIMARY))
      return left(refusal) if refusal

      others.each { |locale, found| texts[locale] = found.first.value if there ? late?(locale, found, english) : true }
      Result.new(
        texts: texts.to_h { |language, text| [ language, with_lines(text, language) ] }, added: texts.to_h { |language, _| [ language, lines(language) ] },
        before: texts, problems: @problems
      )
    end

    # What the shop has now, for a last look before the write and the look
    # after it: { language => Text }, nil for a language it has none in.
    def self.now_in_shop(prepared, languages, client:, references: References.new) = new(prepared, nil, client, references).now(languages)

    def now(languages)
      languages.index_with { |language| language == PRIMARY ? Text.new(value: read_description, outdated: false) : translation(language).first }
    end

    private

    def id = @prepared.shop_product.shopify_product_id
    def lines(language) = @release.lines.fetch(language)
    def labels = lines(PRIMARY).map(&:first)
    def names?(text) = self.class.names?(text, labels)
    def language_name(locale) = PreparedVersionLine::LANGUAGES.fetch(locale) { locale == PRIMARY ? "English" : locale }

    def nothing(code = nil, detail = nil)
      note(code, detail) if code
      Result.new(texts: {}, added: {}, before: {}, problems: @problems)
    end

    def left(why) = nothing("version_lines_not_added", "The lines of the letters are not added: #{why}")

    def in_shop(locale)
      nothing("version_lines_in_shop", "The shop's #{language_name(locale)} description lists versions or names a letter already: it is left as it is, and no line is added to any language.")
    end

    def note(code, detail) = @problems << ProductPlan::Problem.new(code: code, detail: detail, blocks: false)

    def outdated_release
      why = @release.same? ? @release.refusal : "They changed after they were released."
      "The released lines of the letters are not added: #{why}"
    end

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
      return "the shop has the description in \"#{locale}\" too, and the app has no lines in it. That text would be outdated." unless @release.lines.key?(locale)
      return "the shop has more than one #{name} text of the description." unless found.one?
      return "the shop's #{name} text is outdated already: it belongs to an earlier English one. Bring it up to date in Shopify first." if text.outdated
      return nil if self.class.block?(text.value, locale, lines(locale))
      return "the shop's #{name} text lists versions or names a letter already, and its English one does not." if names?(text.value)

      "the end of the shop's #{name} text is not closed, so nothing can be added behind it." unless fits?(text.value, locale)
    end

    # The English text has the lines and a language's does not: a write that
    # broke off between the two, or a translation somebody made without
    # them. Added only where that text is known to be of the English one: it
    # is not outdated, or it is, since a write of ours changed the English
    # text, and neither was changed since.
    def late?(locale, found, english)
      text = found.first
      return false if !@release.lines.key?(locale) || (self.class.block?(text.value, locale, lines(locale)) && !text.outdated)

      name = language_name(locale)
      if !found.one? || (text.outdated && !left_behind?(locale, text, english))
        note("version_lines_not_added", "The lines of the letters are in the shop's English description and cannot be added to the #{name} one: that text is outdated. Bring it up to date in Shopify, with its lines.")
        return false
      end
      return true if self.class.block?(text.value, locale, lines(locale))
      if names?(text.value) || !fits?(text.value, locale)
        note("version_lines_in_shop", "The shop's #{name} description lists versions or names a letter already: it is left as it is.") if names?(text.value)
        return false
      end

      true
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

    # Whether the lines were written since a person released them, and are
    # gone. Not where that write did not show in the shop, or its outcome is
    # not known: then it is sent again.
    def removed?
      push = last_write
      return false unless push && push.created_at >= @release.at

      push.steps.any? { |step| step["name"] == STEP && step["status"] == "ok" } && push.notes.none? { |note| note["code"] == "still_missing" && note["detail"].to_s.start_with?("#{FIELD}:") }
    end

    def with_lines(text, language)
      return text if self.class.block?(text, language, lines(language))

      "#{text}\n#{Imports::DescriptionHtml.versions_block(lines(language), language: language)}"
    end

    # Whether the block behind the text stands for itself, as a browser
    # reads it: not inside a tag or a comment the text leaves open.
    def fits?(text, language)
      whole = with_lines(text, language)
      self.class.block_in(whole, language, lines(language))&.parent&.fragment? || false
    end
  end
end
