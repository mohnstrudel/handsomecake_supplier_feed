module FeedSettings
  # The part of docs/ENVIRONMENT.md that the registry writes
  # (`bin/rails settings:docs`): one table per group and the variables that
  # stay in Heroku. spec/docs/environment_spec.rb fails when the file and
  # the registry disagree, so that a description is changed in one place.
  module Docs
    PATH = "docs/ENVIRONMENT.md".freeze
    BEGIN_MARK = "<!-- settings:begin: written by bin/rails settings:docs from FeedSettings::Registry; edit the registry, not this part -->".freeze
    END_MARK = "<!-- settings:end -->".freeze

    module_function

    def path = Rails.root.join(PATH)

    def render
      movable = Registry.grouped(Registry.movable).map { |_group, title, definitions| section(title, definitions) }
      [ BEGIN_MARK, "", *movable, stays, END_MARK ].join("\n")
    end

    # The file with its generated part written again from the registry.
    def written(text)
      first = text.index(BEGIN_MARK)
      last = text.index(END_MARK)
      raise ArgumentError, "#{PATH} has no generated part: add the two marks #{BEGIN_MARK} and #{END_MARK}" unless first && last && first < last

      text[0...first] + render + text[(last + END_MARK.length)..]
    end

    def current?(text) = written(text) == text

    def section(title, definitions)
      rows = definitions.map do |definition|
        marks = [ ("owner switch" if definition.owner?), ("read at the start" if definition.start?) ].compact
        key = "`#{definition.key}`#{"<br>(#{marks.join(', ')})" if marks.any?}"
        [ key, code(definition.default), accepts(definition), definition.description ]
      end
      table("### #{title}", [ "Setting", "Default", "Accepted", "What it does" ], rows)
    end

    def stays
      rows = Registry.stays.map { |definition| [ "`#{definition.key}`", Registry::STAYS.fetch(definition.stays), definition.description ] }
      table("### #{Registry::GROUPS.fetch(:heroku)}", [ "Variable", "Why it stays", "What it does" ], rows)
    end

    def accepts(definition)
      return definition.choices.map { |choice| "`#{choice}`" }.join(", ") if definition.accepts.is_a?(Array)
      return "`starttls`, `tls`; `none` outside production" if definition.key == "SMTP_ENCRYPTION"

      definition.accepts_text
    end

    def code(value) = value.present? ? "`#{value}`" : "–"

    def table(heading, header, rows)
      lines = [ heading, "", "| #{header.join(' | ')} |", "| #{header.map { '---' }.join(' | ')} |" ]
      lines.concat(rows.map { |row| "| #{row.join(' | ')} |" })
      lines.push("")
      lines.join("\n")
    end
  end
end
