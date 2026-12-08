module Imports
  # The description as the shop receives it. A model writes the heading, the
  # paragraph and the features as plain text; the HTML around them is made
  # here, and every piece of text is escaped.
  module DescriptionHtml
    FEATURES_HEADING = { "en" => "Features", "de" => "Besonderheiten", "fr" => "Caractéristiques" }.freeze

    module_function

    # copy: { "heading", "paragraph", "features" }. nil without a paragraph.
    def render(copy, language: "en")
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
      html
    end

    def escape(text) = ERB::Util.html_escape(text)
  end
end
