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
  desc "Remove the value saved on the settings page: bin/rails settings:clear KEY=<setting> BY=<who>"
  task clear: :environment do
    key = ENV["KEY"].to_s.strip.upcase
    by = ENV["BY"].to_s.squish
    abort "Name the setting and who clears it: bin/rails settings:clear KEY=<setting> BY=<who>." if key.empty? || by.empty?

    definition = FeedSettings::Registry[key]
    abort "#{key} is not a setting the page takes." unless definition&.movable?

    result = FeedSettings::Save.new(by: by).clear(key)
    abort "#{key} was not cleared: #{result.message}" unless result.ok?

    value = FeedSettings::Save.in_effect(definition)
    shown = definition.personal? ? (value ? "set" : "not set") : (value || "none")
    state = result.changed? ? "cleared" : "had no value saved on the page"
    puts "#{key} #{state}. In effect now: #{shown} (#{FeedSettings::Save.source_of(key)})."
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
