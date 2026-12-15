require "rails_helper"
require "rake"

# docs/ENVIRONMENT.md is written from the registry (`bin/rails
# settings:docs`): a description is changed in the registry, and the file
# follows. This fails when they disagree.
RSpec.describe "docs/ENVIRONMENT.md" do
  let(:path) { Rails.root.join(FeedSettings::Docs::PATH) }

  it "holds the settings part as the registry writes it" do
    expect(FeedSettings::Docs.current?(path.read)).to be(true),
      "docs/ENVIRONMENT.md and FeedSettings::Registry disagree: run bin/rails settings:docs"
  end

  it "names every setting of the registry once, in its group" do
    text = path.read
    FeedSettings::Registry.all.each do |definition|
      expect(text.scan(/^\| `#{definition.key}`/).size).to eq(1), definition.key
    end
  end

  it "notices a description changed in the registry, a setting added, and a hand edit of the written part" do
    text = path.read
    definition = FeedSettings::Registry["SYNC_MAX_PAGES"]
    changed = definition.with(description: "#{definition.description} Changed.")
    stub_const("FeedSettings::Registry::ALL", FeedSettings::Registry::ALL.map { |item| item.equal?(definition) ? changed : item })
    expect(FeedSettings::Docs.current?(text)).to be(false)

    stub_const("FeedSettings::Registry::ALL", FeedSettings::Registry::ALL.reject { |item| item.key == "SYNC_MAX_PAGES" })
    expect(FeedSettings::Docs.current?(text)).to be(false)

    stub_const("FeedSettings::Registry::ALL", FeedSettings::Registry::ALL)
    expect(FeedSettings::Docs.current?(text.sub("| `HTTP_MAX_RETRIES`", "| `HTTP_MAX_RETRIES` "))).to be(false)
  end

  it "keeps the hand-written part as it is" do
    text = path.read
    edited = text.sub("## Notes per area", "## Notes per area\n\nA hand-written line.")

    expect(FeedSettings::Docs.current?(edited)).to be(true)
    expect { FeedSettings::Docs.written("no marks") }.to raise_error(ArgumentError, /no generated part/)
  end

  it "is written by the task, which changes nothing when the file is current" do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
    Dir.mktmpdir do |directory|
      copy = Pathname(directory).join("ENVIRONMENT.md")
      allow(FeedSettings::Docs).to receive(:path).and_return(copy)

      copy.write(path.read)
      expect { Rake::Task["settings:docs"].execute }.to output("docs/ENVIRONMENT.md is current.\n").to_stdout
      expect(copy.read).to eq(path.read)

      copy.write(path.read.sub("| `HTTP_MAX_RETRIES`", "| `HTTP_MAX_RETRIES` "))
      expect { Rake::Task["settings:docs"].execute }.to output("docs/ENVIRONMENT.md written from the registry.\n").to_stdout
      expect(copy.read).to eq(path.read)
    end
  end
end
