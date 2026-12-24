module Imports
  # The description as the shop receives it. A model writes the heading, the
  # paragraph and the features as plain text; the HTML around them is made
  # here, and every piece of text is escaped.
  module DescriptionHtml
    FEATURES_HEADING = { "en" => "Features", "de" => "Besonderheiten", "fr" => "Caractéristiques" }.freeze
    # The heading over the lines that say what a variant's letter stands
    # for (#117; PreparedProduct#version_lines_for).
    VERSIONS_HEADING = { "en" => "Versions", "de" => "Versionen", "fr" => "Versions" }.freeze

    module_function

    # copy: { "heading", "paragraph", "features" }. nil without a paragraph.
    # versions: [[label, text], …], what the letters of the variants stand
    # for: a list of its own after the features, "A: Kim Dokja". They are
    # no part of the copy: a description without a paragraph is none, with
    # or without them.
    def render(copy, language: "en", versions: [])
      copy = copy.to_h
      paragraph = copy["paragraph"].to_s.squish
      return nil if paragraph.empty?

      heading = copy["heading"].to_s.squish
      features = Array(copy["features"]).filter_map { |feature| feature.to_s.squish.presence }
      html = +""
      html << "<h3>#{escape(heading)}</h3>\n" if heading.present?
      html << "<p>#{escape(paragraph)}</p>"
      if features.any?
        html << "\n<h4>#{escape(FEATURES_HEADING.fetch(language.to_s, FEATURES_HEADING.fetch('en')))}</h4>\n<ul>\n"
        features.each { |feature| html << "  <li>#{escape(feature)}</li>\n" }
        html << "</ul>"
      end
      block = versions_block(versions, language: language)
      html << "\n#{block}" if block
      html
    end

    # The heading and the list of the lines alone, or nil where there is
    # none: the end of a description, and what a push adds to the one the
    # shop has once a person released it (Shopify::ReleasedLines).
    def versions_block(versions, language: "en")
      lines = version_texts(versions)
      return nil if lines.empty?

      "<h4>#{escape(versions_heading(language))}</h4>\n<ul>\n#{lines.map { |line| "  <li>#{escape(line)}</li>\n" }.join}</ul>"
    end

    def versions_heading(language) = VERSIONS_HEADING.fetch(language.to_s, VERSIONS_HEADING.fetch("en"))

    # Each line as it is read: "A: Kim Dokja".
    def version_texts(versions)
      versions.filter_map { |label, text| "#{label.to_s.squish}: #{text.to_s.squish}" if label.to_s.squish.present? && text.to_s.squish.present? }
    end

    def escape(text) = ERB::Util.html_escape(text)
  end
end
