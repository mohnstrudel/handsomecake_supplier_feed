require "tmpdir"

module Images
  # Reads and rewrites image files with libvips (gem ruby-vips). The library
  # is loaded when the first image is processed, so the application starts
  # without it; `Images::Processor.problem` says whether it is usable.
  #
  # The files come from a supplier's CDN and are not trusted:
  # * the format is read from the file's first bytes, and only JPEG, PNG,
  #   GIF, WebP and AVIF go any further;
  # * libvips is told to refuse its loaders for other, riskier formats
  #   (documents, vector graphics, anything read through ImageMagick);
  # * an image with more pixels than MAX_PIXELS is refused before its pixels
  #   are read;
  # * only the first frame of an animation is read;
  # * a damaged or truncated file is an error, not a half-read picture.
  #
  # libvips reads an image in strips and scales while it reads, so a 20 MB
  # original costs a few megabytes of memory, not its uncompressed size.
  class Processor
    Info = Data.define(:format, :width, :height)

    SIGNATURES = {
      jpeg: ->(head) { head.start_with?("\xFF\xD8\xFF".b) },
      png: ->(head) { head.start_with?("\x89PNG\r\n\x1A\n".b) },
      gif: ->(head) { head.start_with?("GIF87a".b, "GIF89a".b) },
      webp: ->(head) { head[0, 4] == "RIFF".b && head[8, 4] == "WEBP".b },
      avif: ->(head) { head[4, 4] == "ftyp".b && %w[avif avis].include?(head[8, 4]) }
    }.freeze
    MAX_PIXELS = 100_000_000
    WHITE = [ 255, 255, 255 ].freeze
    JPEG_QUALITY = 85
    # Worker threads inside libvips. A job thread scales one image at a time.
    THREADS = 2
    # A 1 x 1 PNG.
    PROBE_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC".unpack1("m").freeze

    class << self
      # The Vips module, set up once. Raises ProcessingError when the
      # library is not installed.
      def vips
        @vips ||= begin
          # libvips prints a line to stderr for every damaged file, past the
          # application's log format. The damage is raised as an error and
          # reported anyway. The variable must be set before the library starts.
          ENV["VIPS_WARNING"] ||= "1"
          require "vips"
          raise ProcessingError, "libvips #{Vips.version_string} is too old: 8.13 or newer is needed" unless Vips.at_least_libvips?(8, 13)

          Vips.block_untrusted(true)
          # No operation cache: the files are temporary and never read twice.
          Vips.cache_set_max(0)
          Vips.concurrency_set(THREADS)
          Vips
        end
      rescue LoadError => e
        raise ProcessingError, "libvips is not installed or cannot be loaded: #{e.message.lines.first.to_s.strip.truncate(200)}"
      end

      # nil when an image can be read, otherwise the reason why not. Asked
      # before work that depends on images starts.
      def problem
        Dir.mktmpdir("image-check-") do |dir|
          path = File.join(dir, "probe.png")
          File.binwrite(path, PROBE_PNG)
          new.info(path)
        end
        nil
      rescue Error => e
        e.message
      end
    end

    def format_of(path)
      head = File.binread(path, 16).to_s
      SIGNATURES.each { |format, matches| return format if matches.call(head) }

      raise UnsupportedFormatError, "#{File.basename(path)} is not a JPEG, PNG, GIF, WebP or AVIF image"
    end

    # Format and size, from the file's header.
    def info(path)
      format = format_of(path)
      working_on(path) do |vips|
        header = header(vips, path)
        Info.new(format: format, width: header.width, height: header.height)
      end
    end

    # Writes a JPEG whose longer side is at most max_side. Never enlarges.
    def resize(path, output:, max_side:)
      image = load(path, box: max_side)
      write_jpeg(image, output)
      Info.new(format: :jpeg, width: image.width, height: image.height)
    end

    # The picture as 8-bit sRGB without transparency, upright, scaled to fit
    # into box x box. enlarge: also scale a smaller picture up to the box.
    def load(path, box:, enlarge: false)
      format_of(path)
      working_on(path) do |vips|
        header(vips, path)
        image = vips::Image.thumbnail(path.to_s, box, height: box, size: enlarge ? :both : :down, fail_on: :error)
        image = image.colourspace(:srgb) unless image.interpretation == :srgb
        image = image.flatten(background: WHITE) if image.has_alpha?
        image = image.cast(:uchar) unless image.format == :uchar
        image
      end
    end

    def write_jpeg(image, output)
      working_on(output) { image.jpegsave(output.to_s, Q: JPEG_QUALITY, strip: true) }
    end

    # The visual fingerprint of the picture (Images::Fingerprint), under the
    # guards every file gets, from the picture upright, on white, in 8-bit
    # sRGB: the same file gives the same fingerprint, the same picture saved
    # again, smaller or larger, one that is alike.
    def fingerprint(path)
      image = load(path, box: Fingerprint::BOX)
      working_on(path) do
        # Read once: the file is read in sequence, and the picture is used twice.
        image = image.copy_memory
        grey = pixels(image.colourspace(:b_w), Fingerprint::HASH_WIDTH, Fingerprint::HASH_HEIGHT, bands: 1)
        tone = pixels(image, Fingerprint::TONE_SIDE, Fingerprint::TONE_SIDE, bands: 3)
        Fingerprint.from(grey: grey, tone: tone)
      end
    end

    private

    # The values of the picture forced to width x height, row by row.
    def pixels(image, width, height, bands:)
      image = image.extract_band(0, n: bands) if image.bands > bands
      raise ProcessingError, "the picture has #{image.bands} bands, #{bands} were expected" unless image.bands == bands

      small = image.thumbnail_image(width, height: height, size: :force)
      small = small.cast(:uchar) unless small.format == :uchar
      small.write_to_memory.unpack("C*")
    end

    def header(vips, path)
      image = vips::Image.new_from_file(path.to_s, access: :sequential, fail_on: :error)
      if image.width * image.height > MAX_PIXELS
        raise ProcessingError, "#{File.basename(path)} has #{image.width} x #{image.height} pixels, more than the #{MAX_PIXELS} that are processed"
      end

      image
    end

    # The library is resolved before the rescue names its error class, so a
    # missing library is reported as such.
    def working_on(path)
      vips = self.class.vips
      begin
        yield vips
      rescue vips::Error => e
        raise ProcessingError, "libvips could not process #{File.basename(path.to_s)}: #{e.message.lines.first.to_s.strip.truncate(300)}"
      end
    end
  end
end
