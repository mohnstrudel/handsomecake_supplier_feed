# Stands in for Images::Workspace in specs of the model tasks: no download and
# no image library. It keeps count of what a real workspace would have fetched.
class FakeWorkspace
  attr_reader :downloads, :sheets, :renditions, :fingerprinted

  # files: image id => bytes; failures: image id => error raised on fetch;
  # unreadable: ids whose file is not an image; fingerprints: image id =>
  # the visual fingerprint of its file (an Images::Fingerprint or its text),
  # otherwise one worked out from the file's hash (FakeWorkspace.fingerprint);
  # origins: image id => the ETag its response states, as the header has it
  # (none where an image is not named).
  def initialize(files: {}, failures: {}, unreadable: [], fingerprints: {}, origins: {})
    @files = files
    @origins = origins
    @failures = failures
    @unreadable = unreadable
    @fingerprints = fingerprints
    @entries = {}
    @downloads = []
    @sheets = []
    @renditions = []
    @fingerprinted = []
  end

  # A visual fingerprint that says enough (12 bits always set, 12 never),
  # the same for the same bytes, and alike to no other file's but by chance
  # (about one in ten million).
  def self.fingerprint(sha256)
    bytes = [ sha256 ].pack("H*").bytes
    bits = (sha256[0, 16].to_i(16) | 0xFFF) & ~(0xFFF << 52)
    Images::Fingerprint.new(version: Images::Fingerprint::VERSION, bits: bits, tone: (bytes * 2).first(Images::Fingerprint::TONES))
  end

  def fetched(image) = @entries[image.id]

  def fingerprint(entry)
    @fingerprinted << entry.image.id
    return nil if @unreadable.include?(entry.image.id)

    stated = @fingerprints[entry.image.id]
    stated.is_a?(String) ? Images::Fingerprint.parse(stated) : (stated || self.class.fingerprint(entry.sha256))
  end

  def fetch(image)
    @entries[image.id] ||= begin
      raise @failures[image.id] if @failures.key?(image.id)

      bytes = @files.fetch(image.id) { "bytes of image #{image.id}" }
      sha256 = Digest::SHA256.hexdigest(bytes)
      image.update_columns(sha256: sha256, sha256_at: Time.current)
      @downloads << image.id
      Images::Workspace::Entry.new(
        image: image, path: file("original-#{image.id}", bytes), sha256: sha256, byte_size: bytes.bytesize,
        origin_hash: Images::ReviewedFile.origin_hash(@origins[image.id])
      )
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
