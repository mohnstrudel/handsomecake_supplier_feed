module Ai
  # The product's photos as a model is shown them: by the product analysis,
  # by the description where the text in use sends photos (owner,
  # 2026-12-11), by the variant options (owner, 2026-12-14 and
  # 2026-12-15), and on numbered contact sheets by the image framing
  # (#sheets; owner, 2026-12-15, #80). Approved images only, the first
  # MAX_IMAGES in gallery order, scaled to IMAGE_SIDE
  # (Prompts::ProductAnalysis). An image the content review excluded or
  # could not decide about, and one a person left out, is never among them
  # (AGENTS.md, "Only approved images are handed on").
  #
  # A part fetches its file only when its request is really sent
  # (Ai::ImagePart): a question answered before needs no download, and the
  # workspace of a run fetches a file once for every request of the run.
  # The file must be the one the content review approved
  # (Images::ReviewedFile: the reviewed bytes, or a file the origin names by
  # the hash it stated for the reviewed one); a file that changed at the
  # supplier since is not shown, and its content review is due again
  # (Images::ChangedError).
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

    # The numbered contact sheets of a gallery (Images::ContactSheet), nine
    # photos a sheet, the numbers running on across the sheets: numbers are
    # the photos' numbers on their tiles, verdicts the photos in that order.
    Sheet = Data.define(:numbers, :verdicts, :part)

    # verdicts: in gallery order. The first max approved ones, on sheets.
    # A sheet's identity is known from the hashes of its files: its files
    # are fetched, each checked against the file the content review
    # approved, only when its request is really sent.
    def sheets(verdicts, workspace:, max:)
      approved = verdicts.select(&:approved?).first(max)
      approved.each_with_index.each_slice(Images::ContactSheet::MAX_TILES).map do |slice|
        tiles = slice.map { |verdict, index| Images::ContactSheet::Tile.new(path: nil, number: index + 1, sha256: verdict.sha256) }
        part = ImagePart.new(identity: Images::ContactSheet.identity(tiles)) do
          workspace.contact_sheet(slice.to_h { |verdict, index| [ index + 1, approved_file(verdict, workspace) ] })
        end
        Sheet.new(numbers: tiles.map(&:number), verdicts: slice.map(&:first), part: part)
      end
    end

    def part(verdict, workspace:)
      raise ArgumentError, "Image #{verdict.image.id} is not approved; only an approved image is shown to a model." unless verdict.approved?

      side = Prompts::ProductAnalysis::IMAGE_SIDE
      ImagePart.new(identity: "image:#{side}:#{verdict.sha256}") do
        workspace.rendition(approved_file(verdict, workspace), max_side: side)
      end
    end

    # The workspace's file of an approved image, which must be the one the
    # content review approved: the verdict belongs to the file that was
    # reviewed, not to its URL. The same bytes, or, where the supplier's CDN
    # compressed the file again, the file the origin still names by the
    # hash it stated at the review (Images::ReviewedFile; #120).
    def approved_file(verdict, workspace)
      raise ArgumentError, "Image #{verdict.image.id} is not approved; only an approved image is shown to a model." unless verdict.approved?

      entry = workspace.fetch(verdict.image)
      raise Images::ChangedError, verdict.image unless Images::ReviewedFile.same?(verdict, entry)

      entry
    end
  end
end
