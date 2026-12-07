# Stands in for Images::Workspace in specs of the model tasks: no download and
# no image library. It keeps count of what a real workspace would have fetched.
class FakeWorkspace
  attr_reader :downloads, :sheets, :renditions

  # files: image id => bytes; failures: image id => error raised on fetch;
  # unreadable: ids whose file is not an image.
  def initialize(files: {}, failures: {}, unreadable: [])
    @files = files
    @failures = failures
    @unreadable = unreadable
    @entries = {}
    @downloads = []
    @sheets = []
    @renditions = []
  end

  def fetch(image)
    @entries[image.id] ||= begin
      raise @failures[image.id] if @failures.key?(image.id)

      bytes = @files.fetch(image.id) { "bytes of image #{image.id}" }
      sha256 = Digest::SHA256.hexdigest(bytes)
      image.update_columns(sha256: sha256, sha256_at: Time.current)
      @downloads << image.id
      Images::Workspace::Entry.new(image: image, path: file("original-#{image.id}", bytes), sha256: sha256, byte_size: bytes.bytesize)
    end
  end

  def readable!(entry)
    raise Images::UnsupportedFormatError, "original-#{entry.image.id} is not a JPEG, PNG, GIF, WebP or AVIF image" if @unreadable.include?(entry.image.id)
  end

  def rendition(entry, max_side:)
    @renditions << [ entry.image.id, max_side ]
    path = file("rendition-#{entry.image.id}-#{max_side}", "rendition #{max_side} of #{entry.sha256}")
    Images::Workspace::Rendition.new(path: path, width: max_side, height: max_side, sha256: entry.sha256, max_side: max_side)
  end

  def contact_sheet(entries_by_number)
    tiles = entries_by_number.map { |number, entry| Images::ContactSheet::Tile.new(path: entry.path, number: number, sha256: entry.sha256) }
    @sheets << tiles.map(&:number)
    columns = [ tiles.size, 3 ].min
    rows = (tiles.size + 2) / 3
    Images::ContactSheet::Sheet.new(
      path: file("sheet-#{@sheets.size}", "sheet of #{tiles.map(&:sha256).join}"), width: columns * 512, height: rows * 512,
      numbers: tiles.map(&:number), identity: Images::ContactSheet.identity(tiles)
    )
  end

  private

  def dir = @dir ||= Dir.mktmpdir("fake-workspace-")

  def file(name, bytes)
    path = File.join(dir, name)
    File.binwrite(path, bytes)
    path
  end
end
