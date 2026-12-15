namespace :settings do
  desc "Write the settings part of docs/ENVIRONMENT.md from the registry (FeedSettings::Registry)"
  task docs: :environment do
    path = FeedSettings::Docs.path
    text = path.read
    written = FeedSettings::Docs.written(text)
    if written == text
      puts "#{FeedSettings::Docs::PATH} is current."
    else
      path.write(written)
      puts "#{FeedSettings::Docs::PATH} written from the registry."
    end
  end

  # The way back in when the settings page cannot be reached (a wrong
  # APP_HOST, a value that keeps the app from working): on the app,
  # `heroku run bin/rails settings:clear KEY=APP_HOST BY=<who>`. A one-off
  # dyno passes no host check. It removes the page's value and nothing else,
  # through FeedSettings::Save, which records the change; Heroku's value, or
  # the default, holds again.
  #
  # An owner switch takes two steps (review of #76): Heroku may hold a value
  # the page held back (the page says `off`, Heroku a stale `drafts`), so the
  # task first says what would be in effect afterwards and from where, and
  # changes nothing; CONFIRM=yes clears.
  desc "Remove the value saved on the settings page: bin/rails settings:clear KEY=<setting> BY=<who> [CONFIRM=yes for an owner switch]"
  task clear: :environment do
    key = ENV["KEY"].to_s.strip.upcase
    by = ENV["BY"].to_s.squish
    abort "Name the setting and who clears it: bin/rails settings:clear KEY=<setting> BY=<who>." if key.empty? || by.empty?

    confirm = ENV["CONFIRM"].to_s.strip.downcase
    abort "CONFIRM takes yes or nothing." unless [ "", "yes" ].include?(confirm)

    definition = FeedSettings::Registry[key]
    abort "#{key} is not a setting the page takes." unless definition&.movable?

    show = ->(value) { definition.personal? ? (value ? "set" : "not set") : (value || "none") }
    save = FeedSettings::Save.new(by: by)

    if definition.owner? && confirm != "yes"
      unless Setting.exists?(key: key)
        puts "#{key} has no value saved on the page: nothing to clear."
        next
      end

      check = save.check(key, nil, clear: true)
      abort "#{key} would not be cleared: #{check.message}" unless check.ok?

      after = save.proposed(key, nil, clear: true)
      source = FeedSettings.heroku(key).to_s.strip.present? ? "Heroku" : "default"
      puts "#{key} is an owner switch. Cleared, it would be: #{show.call(after)} (from #{source}). Nothing was changed."
      puts "To clear it: bin/rails settings:clear KEY=#{key} BY=<who> CONFIRM=yes"
      next
    end

    result = save.clear(key)
    abort "#{key} was not cleared: #{result.message}" unless result.ok?

    value = FeedSettings::Save.in_effect(definition)
    state = result.changed? ? "cleared" : "had no value saved on the page"
    puts "#{key} #{state}. In effect now: #{show.call(value)} (#{FeedSettings::Save.source_of(key)})."
  end
end

namespace :admin do
  # Who may change an owner switch on the settings page (#76): an
  # administrator marked here, on the app, by a person with access to it
  # (`heroku run bin/rails admin:owner EMAIL=<address>`). No page, seed,
  # migration or deploy sets the mark. REVOKE=yes takes it away.
  desc "Mark an administrator as owner (owner switches on the settings page): bin/rails admin:owner EMAIL=<address> [REVOKE=yes]"
  task owner: :environment do
    email = ENV["EMAIL"].to_s.strip.downcase
    abort "Name the administrator: bin/rails admin:owner EMAIL=<address> (REVOKE=yes takes the mark away)." if email.empty?

    revoke = ENV["REVOKE"].to_s.strip.downcase
    abort "REVOKE takes yes or nothing." unless [ "", "yes" ].include?(revoke)

    admin = AdminUser.find_by(email: email) or abort "No administrator has that address: create one first (bin/rails admin:create)."
    owner = revoke != "yes"
    admin.update_column(:owner, owner) unless admin.owner == owner
    EventLog.info("admin.owner", admin: admin.id, owner: owner)
    count = AdminUser.where(owner: true).count
    puts "#{email} is #{owner ? 'an owner' : 'no owner'} now. Owners: #{count}."
  end
end
