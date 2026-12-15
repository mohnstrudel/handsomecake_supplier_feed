module Admin
  # The settings page (#76; docs/ENVIRONMENT.md): every setting of
  # FeedSettings::Registry with its description, the value in effect, where
  # it comes from (the page, Heroku or the default), its default and what
  # the page accepts. It reads only: in this version nothing here saves,
  # clears or takes over a value, and no route but GET leads here.
  #
  # A secret is "set" or "not set", never a value; so is a personal value
  # here. The development-only variables are listed in docs/ENVIRONMENT.md
  # alone.
  class SettingsController < BaseController
    def index
      @query = text_param(:q)
      entries = FeedSettings::Registry.all.reject { |definition| definition.stays == :development }
                                    .map { |definition| FeedSettings::Entry.for(definition) }
      @invalid = entries.select(&:invalid?)
      @refused = entries.select(&:heroku_refused?)
      @waiting = entries.select(&:waits_for_restart?)
      @groups = FeedSettings::Registry.grouped(entries.select { |entry| entry.matches?(@query) }.map(&:definition)).map do |group, title, definitions|
        [ group, title, definitions.map { |definition| entries.find { |entry| entry.definition == definition } } ]
      end
      @count = @groups.sum { |_, _, members| members.size }
      @boot_state = BootSettings.state
    end

    def show
      definition = FeedSettings::Registry[params[:key]]
      raise ActiveRecord::RecordNotFound, "No such setting" if definition.nil? || definition.stays == :development

      @entry = FeedSettings::Entry.for(definition)
      @boot_state = BootSettings.state
    end
  end
end
