require "fileutils"
require "tmpdir"

module Images
  # The files of one product's gallery while it is being looked at: every
  # original is downloaded at most once, and the smaller renditions and
  # contact sheets made from it lie next to it. The directory and everything
  # in it are gone when the block ends.
  #
  # So is the memory of the pictures: Ruby does not see how large they are,
  # and left to itself the garbage collector comes only after several
  # products, by which time what they left has added up (#149). A workspace
  # that fetched something therefore ends with a collection.
  #
  #   Images::Workspace.open(supplier) do |workspace|
  #     entry = workspace.fetch(image)                      # original + SHA-256 + the origin's hash
  #     small = workspace.rendition(entry, max_side: 768)   # JPEG for a model
  #     print = workspace.fingerprint(entry)                # Images::Fingerprint
  #   end
  class Workspace
    # origin_hash: the hash the origin stated for the file, where the
    # response had one (Images::ReviewedFile).
    Entry = Data.define(:image, :path, :sha256, :byte_size, :origin_hash) do
      def initialize(origin_hash: nil, **rest) = super
    end
    Rendition = Data.define(:path, :width, :height, :sha256, :max_side)

    def self.open(supplier, **options)
      Dir.mktmpdir("gallery-") do |dir|
        workspace = new(supplier, dir, **options)
        yield workspace
      ensure
        GC.start if workspace&.downloads&.any?
      end
    end

    # The ids of the images that were really fetched from the supplier.
    attr_reader :downloads

    def initialize(supplier, dir, download: nil, processor: Processor.new)
      @dir = dir
      @download = download || Download.new(supplier)
      @processor = processor
      @entries = {}
      @renditions = {}
      @readable = {}
      @fingerprints = {}
      @sheets = 0
      @downloads = []
    end

    def fetch(image)
      @entries[image.id] ||= begin
        path = File.join(@dir, "original-#{image.id}")
        result = @download.call(image) do |download|
          FileUtils.cp(download.path, path)
          download
        end
        @downloads << image.id
        Entry.new(image: image, path: path, sha256: result.sha256, byte_size: result.byte_size, origin_hash: result.origin_hash)
      end
    end

    # The entry of an image this workspace has fetched, or nil. Never a request.
    def fetched(image) = @entries[image.id]

    # The visual fingerprint of a fetched file (Images::Fingerprint), or nil
    # for a file libvips cannot read: such a file has none.
    def fingerprint(entry)
      @fingerprints.fetch(entry.sha256) do
        @fingerprints[entry.sha256] = begin
          @processor.fingerprint(entry.path)
        rescue Error
          nil
        end
      end
    end

    # Raises Images::Error for a file that is not an image the application can read.
    def readable!(entry)
      @readable[entry.sha256] ||= @processor.info(entry.path)
    end

    def rendition(entry, max_side:)
      @renditions[[ entry.sha256, max_side ]] ||= begin
        path = File.join(@dir, "rendition-#{entry.sha256[0, 16]}-#{max_side}.jpg")
        info = @processor.resize(entry.path, output: path, max_side: max_side)
        Rendition.new(path: path, width: info.width, height: info.height, sha256: entry.sha256, max_side: max_side)
      end
    end

    # entries_by_number: { 1 => entry, 2 => entry, ... } in the order of the tiles.
    def contact_sheet(entries_by_number)
      tiles = entries_by_number.map { |number, entry| ContactSheet::Tile.new(path: entry.path, number: number, sha256: entry.sha256) }
      @sheets += 1
      ContactSheet.new(processor: @processor).build(tiles, output: File.join(@dir, "sheet-#{@sheets}.jpg"))
    end
  end
end
