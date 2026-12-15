module Ai
  # The product's photos as a model is shown them: by the product analysis,
  # by the description where the text in use sends photos (owner,
  # 2026-12-11), and by the variant options (owner, 2026-12-14 and
  # 2026-12-15). Approved images only, the first MAX_IMAGES in gallery
  # order, scaled to IMAGE_SIDE (Prompts::ProductAnalysis). An image the
  # content review excluded or could not decide about, and one a person
  # left out, is never among them (AGENTS.md, "Only approved images are
  # handed on").
  #
  # A part fetches its file only when its request is really sent
  # (Ai::ImagePart): a question answered before needs no download, and the
  # workspace of a run fetches a file once for every request of the run.
  # The file must be the one the content review approved; a file that
  # changed at the supplier since is not shown.
  module Photos
    module_function

    # images: in gallery order, anything that says whether it is approved
    # (Ai::Tasks::ReviewGallery::Verdict, PreparedImage).
    def chosen(images) = images.select(&:approved?).first(Prompts::ProductAnalysis::MAX_IMAGES)

    # At most count approved images, spread evenly over the approved ones in
    # gallery order, the first and the last among them: for a comparison of
    # versions, which the first few photos often show one of only (#79).
    def spread(images, count)
      approved = images.select(&:approved?)
      return approved if approved.size <= count
      return approved.first(count) if count < 2

      (0...count).map { |index| approved[Rational(index * (approved.size - 1), count - 1).round] }.uniq
    end

    # verdicts: Ai::Tasks::ReviewGallery::Verdict, in gallery order.
    def parts(verdicts, workspace:) = chosen(verdicts).map { |verdict| part(verdict, workspace: workspace) }

    def part(verdict, workspace:)
      raise ArgumentError, "Image #{verdict.image.id} is not approved; only an approved image is shown to a model." unless verdict.approved?

      side = Prompts::ProductAnalysis::IMAGE_SIDE
      ImagePart.new(identity: "image:#{side}:#{verdict.sha256}") do
        entry = workspace.fetch(verdict.image)
        # The verdict belongs to the file that was reviewed, not to its URL.
        unless entry.sha256 == verdict.sha256
          raise Images::Error, "Image #{verdict.image.id} changed at the supplier after its content review; it has to be reviewed again."
        end

        workspace.rendition(entry, max_side: side)
      end
    end
  end
end
