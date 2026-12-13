module Images
  # The visual fingerprint of a photo (owner, 2026-12-13; docs/IMPORT.md, "A
  # successor listing"): what tells a photo the supplier saved again, with
  # another compression or at another size, from another photo, where the
  # SHA-256 of the file no longer agrees. Images::Processor#fingerprint makes
  # it from the picture's pixels; no model sees it.
  #
  # bits: a dHash. The picture in grey, forced to 9 x 8 pixels; row by row,
  # a bit is set where a pixel is brighter than its right neighbour: 64 bits.
  # tone: the picture forced to 4 x 4 pixels, the 16 mean colours as 48
  # numbers (red, green, blue). A grey dHash does not see colour, and tone
  # does, so that a recoloured edition is not taken for the same photo.
  #
  # A hash of 64 bits and 48 numbers: no picture can be shown from it. It is
  # stored as text (prepared_images.visual_hash): "1:<16 hex>:<96 hex>".
  Fingerprint = Data.define(:version, :bits, :tone)

  class Fingerprint
    VERSION = "1"
    # The picture is scaled to fit this box before it is reduced further, so
    # that a photo at half or at double the size starts from the same picture.
    BOX = 256
    HASH_WIDTH = 9
    HASH_HEIGHT = 8
    TONE_SIDE = 4
    BITS = (HASH_WIDTH - 1) * HASH_HEIGHT
    TONES = TONE_SIDE * TONE_SIDE * 3
    # The thresholds are the code's, not settings (owner, 2026-12-13).
    # A fingerprint with fewer or more bits set says too little to be alike
    # to anything: a flat graphic, a picture that only grows darker from left
    # to right.
    MIN_BITS = 12
    MAX_BITS = 52
    # At most this many of the 64 bits differ between two alike photos ...
    MAX_DISTANCE = 4
    # ... and no colour value differs by more than this (of 255).
    MAX_TONE = 16
    PATTERN = /\A(\d+):(\h{16}):(\h{#{TONES * 2}})\z/

    # From the pixels Processor#fingerprint read: grey, HASH_WIDTH x
    # HASH_HEIGHT values row by row; tone, TONE_SIDE x TONE_SIDE pixels of
    # three values each.
    def self.from(grey:, tone:)
      raise ArgumentError, "the grey picture must have #{HASH_WIDTH * HASH_HEIGHT} values, not #{grey.size}" unless grey.size == HASH_WIDTH * HASH_HEIGHT
      raise ArgumentError, "the tone must have #{TONES} values, not #{tone.size}" unless tone.size == TONES

      bits = 0
      HASH_HEIGHT.times do |row|
        (HASH_WIDTH - 1).times do |column|
          left = grey[(row * HASH_WIDTH) + column]
          bits = (bits << 1) | (left > grey[(row * HASH_WIDTH) + column + 1] ? 1 : 0)
        end
      end
      new(version: VERSION, bits: bits, tone: tone.map(&:to_i))
    end

    # The fingerprint of the stored text, or nil for nothing or something
    # that is not one.
    def self.parse(text)
      match = PATTERN.match(text.to_s) or return nil
      new(version: match[1], bits: match[2].to_i(16), tone: [ match[3] ].pack("H*").unpack("C*"))
    end

    def to_s = "#{version}:#{format('%016x', bits)}:#{tone.pack('C*').unpack1('H*')}"

    def current? = version == VERSION

    def ones = bits.to_s(2).count("1")

    # Whether it says enough to be alike to anything.
    def informative? = ones.between?(MIN_BITS, MAX_BITS)

    # How many of the 64 bits differ.
    def distance(other) = (bits ^ other.bits).to_s(2).count("1")

    # The same photo, saved again: the current version on both sides, both
    # informative, at most MAX_DISTANCE bits and MAX_TONE per colour value
    # apart. A fingerprint of another version is alike to nothing here.
    def alike?(other)
      return false unless other.is_a?(Fingerprint) && current? && other.current?
      return false unless informative? && other.informative?

      distance(other) <= MAX_DISTANCE && tone.zip(other.tone).all? { |mine, theirs| (mine - theirs).abs <= MAX_TONE }
    end
  end
end
