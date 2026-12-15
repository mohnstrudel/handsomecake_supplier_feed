module FeedSettings
  # One setting of the registry (FeedSettings::Registry).
  #
  # * type: what the page takes (FeedSettings::Types).
  # * default: the text docs and the page show for "not set" (nil: none).
  # * accepts: a Range, an Array of choices (or a Proc giving one), or nil
  #   where the type alone says what is accepted.
  # * reader: the FeedSettings method (or a Proc) that gives the value in
  #   effect, for the page and ops:check.
  # * owner: an owner switch. shop: its confirmation names the shop's domain.
  #   production_only: saved in production only (AGENTS.md: never in a
  #   development environment).
  # * read: :call (read where it is used) or :start (read when a process
  #   starts: a saved value takes effect after the next restart).
  # * personal: a value about a person or an address, never shown outside
  #   the settings page.
  # * stays: nil for a setting the page takes; :secret, :platform, :seeding
  #   or :development for one that stays in Heroku.
  Definition = Data.define(:key, :group, :label, :type, :default, :accepts, :unit, :description, :reader,
                           :owner, :shop, :production_only, :read, :personal, :stays) do
    def movable? = stays.nil?
    def secret? = stays == :secret
    def start? = read == :start
    def owner? = owner
    def personal? = personal

    # Whether the page may show its value: never a secret's or a seeding
    # note's, and a personal one only as "set" in this version.
    def value_shown? = movable? ? !personal : stays == :platform

    # The choices of a choice type, as they hold in this environment.
    def choices
      list = accepts.respond_to?(:call) ? accepts.call : accepts
      list.is_a?(Array) ? list : nil
    end

    def range = accepts.is_a?(Range) ? accepts : nil

    # What the page accepts, in words.
    def accepts_text
      return choices.map { |choice| "`#{choice}`" }.join(", ") if choices
      return "#{Types.format_number(range.begin)} to #{Types.format_number(range.end)}#{" #{unit}" if unit}" if range

      Types::SENTENCES.fetch(type, "")
    end
  end
end
