require "rails_helper"

# The product's photos as a model is shown them (docs/AI.md): by the analysis,
# and by the description where the text in use sends them.
RSpec.describe Ai::Photos do
  let(:product) { create(:product, :published) }
  let(:workspace) { FakeWorkspace.new }

  def verdict(status, position: 0)
    image = create(:product_image, product: product, position: position)
    Ai::Tasks::ReviewGallery::Verdict.new(
      image: image, sha256: Digest::SHA256.hexdigest("bytes of image #{image.id}"), status: status, reasons: [], note: nil, basis: nil, decided_by: nil, source: :stored
    )
  end

  it "are the approved images, the first five in gallery order, each named by the file that was reviewed" do
    gallery = %w[approved excluded approved manual_review approved approved approved approved].each_with_index.map { |status, index| verdict(status, position: index) }
    shown = gallery.select(&:approved?).first(5)

    parts = described_class.parts(gallery, workspace: workspace)

    expect(described_class.chosen(gallery)).to eq(shown)
    expect(parts.map(&:identity)).to eq(shown.map { |approved| "image:768:#{approved.sha256}" })
    expect(parts.map(&:detail).uniq).to eq(%w[high])
    expect(workspace.downloads).to be_empty
  end

  it "never makes a part of an image that is not approved" do
    %w[excluded manual_review].each do |status|
      expect { described_class.part(verdict(status), workspace: workspace) }.to raise_error(ArgumentError, /is not approved; only an approved image is shown to a model/)
    end
    expect(described_class.parts([ verdict("excluded"), verdict("manual_review") ], workspace: workspace)).to eq([])
  end

  it "fetches a file when it is sent, once for the requests of a workspace, at 768 px" do
    approved = verdict("approved")
    first, second = Array.new(2) { described_class.part(approved, workspace: workspace) }

    expect([ first.width, first.height, second.width ]).to eq([ 768, 768, 768 ])
    expect(File.read(first.path)).to eq("rendition 768 of #{approved.sha256}")
    expect(workspace.downloads).to eq([ approved.image.id ])
  end

  it "refuses a file that is not the one the content review approved" do
    approved = verdict("approved")
    changed = FakeWorkspace.new(files: { approved.image.id => "other bytes" })

    expect { described_class.part(approved, workspace: changed).path }.to raise_error(Images::Error, "Image #{approved.image.id} changed at the supplier after its content review; it has to be reviewed again.")
  end
end
