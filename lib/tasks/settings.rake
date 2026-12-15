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
end
