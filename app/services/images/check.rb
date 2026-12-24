require "active_support/number_helper"

module Images
  # The image work of the content review on the machine it runs on, without
  # a model: bin/rails images:check PRODUCT=<supplier product ID>
  # (docs/HEROKU_DEPLOYMENT.md, "Switching on stage 1"). It shows whether
  # libvips loads and does its work there, how long that takes, and how much
  # memory the process needed.
  #
  # Up to LIMIT approved images of one listing, in gallery order, go through
  # the code the content review and the analysis use: Images::Workspace
  # fetches each file through Images::Download (the supplier's Http::Client:
  # allow-list, SSRF guard, rate limit) into a temporary directory; the file
  # must be the one the review approved; libvips reads it
  # (Workspace#readable!) and scales it for a closer look
  # (Ai::Tasks::ReviewGallery::SINGLE_IMAGE_SIDE) and for the analysis
  # (Ai::Photos); and the files become one numbered contact sheet
  # (Workspace#contact_sheet). No model is asked.
  #
  # Approved images only (AGENTS.md): an image the review excluded or could
  # not decide about, or one a person left out, is never fetched, and nothing
  # of a product excluded for its content is. Nothing is kept: the directory
  # goes when the check ends, also when an image fails. The download does not
  # record the file's hash (Download, record: false); the one row a request
  # to an image host changes is the host's next request slot (Http::Throttle).
  class Check
    DEFAULT_LIMIT = 6
    # The tiles of one contact sheet.
    MAX_LIMIT = ContactSheet::MAX_TILES

    # outcome: :processed; :failed (libvips could not process it);
    # :fetch_failed (the download, not libvips); :changed (not the file the
    # review approved, by its bytes and by the origin's hash,
    # Images::ReviewedFile: not processed); :unhashed (the review saw no file of
    # it: not fetched); :unsupported (not a format the application reads, on
    # any machine).
    Image = Data.define(:number, :id, :outcome, :detail, :byte_size, :info, :fetch_seconds, :scale_seconds, :sizes) do
      def initialize(number:, id:, outcome:, detail: nil, byte_size: nil, info: nil, fetch_seconds: nil, scale_seconds: nil, sizes: [])
        super
      end
    end
    Sheet = Data.define(:tiles, :width, :height, :byte_size, :seconds, :problem)

    # libvips_failed: libvips could not be loaded, or could not process an
    # image or the sheet. Everything else (nothing to check, a download that
    # failed) is said and is not a failure of libvips.
    Result = Data.define(:lines, :libvips_failed) do
      def text = lines.join("\n")
      def libvips_failed? = libvips_failed
    end

    def initialize(product_id:, limit: DEFAULT_LIMIT, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @product_id = product_id
      @asked = limit.to_i
      @limit = @asked.clamp(1, MAX_LIMIT)
      @clock = clock
    end

    def call
      @problem = Processor.problem
      listing = Product.includes(:supplier).find_by(id: @product_id)
      return stop("No listing has the ID #{@product_id}. Nothing was fetched.") unless listing

      prepared = PreparedProduct.joins(:primary_source).find_by(prepared_product_sources: { product_id: listing.id })
      return stop(without_preparation(listing)) unless prepared

      @heading = "images:check for listing #{listing.id} (#{listing.supplier.slug} #{listing.external_id}), prepared product #{prepared.id}: " \
                 "\"#{listing.title.to_s.truncate(80)}\""
      if prepared.exclusion_reasons.any? { |reason| reason["code"] == "explicit_content" }
        return stop("The product was excluded for its content. Nothing of it is fetched.")
      end

      gallery = prepared.images.includes(:product_image).to_a
      approved = gallery.select(&:approved?)
      return stop(without_approval(gallery)) if approved.empty?
      return stop("libvips cannot work here, so nothing was fetched.") if @problem

      run(listing, gallery, approved)
    end

    private

    def run(listing, gallery, approved)
      chosen = approved.first(@limit)
      started = @clock.call
      images = []
      sheet = nil
      refusal = nil

      Workspace.open(listing.supplier, download: Download.new(listing.supplier, record: false)) do |workspace|
        entries = []
        chosen.each_with_index do |prepared_image, index|
          image, entry = check(workspace, prepared_image, index + 1)
          images << image
          entries << entry if entry
        rescue Http::BlockedError, Http::RobotsDisallowedError => e
          # A refusal is not worked around (AGENTS.md, rule 7).
          refusal = e.message
          break
        end
        sheet = contact_sheet(workspace, entries)
      end

      failed = images.count { |image| image.outcome == :failed } + (sheet&.problem ? 1 : 0)
      lines = [ "Approved images: #{approved.size} of #{gallery.size} in the gallery. #{chosen_sentence(chosen)} No other image is fetched." ]
      lines.concat(images.map { |image| image_line(image) })
      lines << "  The image host refused access; no further image was requested: #{refusal.truncate(300)}" if refusal
      lines << sheet_line(sheet) if sheet
      lines << format("Total: %.2f s", @clock.call - started)
      lines << libvips_line
      lines << memory_line
      lines << "Nothing was kept: the temporary files are gone. No model was asked."
      lines << verdict(images, failed)
      Result.new(lines: [ @heading, *lines ], libvips_failed: failed.positive?)
    end

    # [Image, the Workspace::Entry of a processed image or nil]
    def check(workspace, prepared_image, number)
      base = { number: number, id: prepared_image.product_image_id }
      if prepared_image.sha256.blank?
        return [ Image.new(**base, outcome: :unhashed, detail: "approved, but the content review saw no file of it: not fetched"), nil ]
      end

      started = @clock.call
      entry = workspace.fetch(prepared_image.product_image)
      fetched = @clock.call
      base.merge!(byte_size: entry.byte_size, fetch_seconds: fetched - started)
      unless ReviewedFile.same?(prepared_image, entry)
        return [ Image.new(**base, outcome: :changed, detail: "the file changed at the supplier after its content review: not processed"), nil ]
      end

      info = workspace.readable!(entry)
      closer = workspace.rendition(entry, max_side: Ai::Tasks::ReviewGallery::SINGLE_IMAGE_SIDE)
      # What the analysis and a description with photos are shown, made as they make it.
      photo = Ai::Photos.part(prepared_image.verdict, workspace: workspace)
      sizes = [ closer, photo ].map { |file| "#{file.width} x #{file.height}" }
      [ Image.new(**base, outcome: :processed, info: info, scale_seconds: @clock.call - fetched, sizes: sizes), entry ]
    rescue Http::BlockedError, Http::RobotsDisallowedError
      raise
    rescue Http::Error, NotAnImageError => e
      [ Image.new(**base, outcome: :fetch_failed, detail: "could not be fetched: #{e.message.truncate(200)}"), nil ]
    rescue UnsupportedFormatError => e
      [ Image.new(**base, outcome: :unsupported, detail: "not processed: #{e.message.truncate(200)}"), nil ]
    rescue ProcessingError => e
      [ Image.new(**base, outcome: :failed, detail: e.message.truncate(300)), nil ]
    end

    def contact_sheet(workspace, entries)
      return nil if entries.empty?

      started = @clock.call
      sheet = workspace.contact_sheet(entries.each_with_index.to_h { |entry, index| [ index + 1, entry ] })
      Sheet.new(tiles: entries.size, width: sheet.width, height: sheet.height, byte_size: File.size(sheet.path), seconds: @clock.call - started, problem: nil)
    rescue ProcessingError => e
      Sheet.new(tiles: entries.size, width: nil, height: nil, byte_size: nil, seconds: nil, problem: e.message.truncate(300))
    end

    def chosen_sentence(chosen)
      return "Checking the first #{chosen.size} (LIMIT=#{@limit})." if @asked == @limit

      "Checking the first #{chosen.size}: LIMIT=#{@asked} is more than one contact sheet holds (#{MAX_LIMIT})."
    end

    def image_line(image)
      prefix = "  #{image.number}. image #{image.id}:"
      fetched = image.fetch_seconds && format("%s, fetched in %.2f s", size(image.byte_size), image.fetch_seconds)
      case image.outcome
      when :processed
        info = image.info
        format("%s %s; %s %d x %d, read and scaled in %.2f s to %s", prefix, fetched, info.format, info.width, info.height, image.scale_seconds, image.sizes.join(" and "))
      when :failed
        "#{prefix} #{fetched}; libvips could not process it: #{image.detail}"
      when :changed, :unsupported
        "#{prefix} #{fetched}; #{image.detail}"
      else
        "#{prefix} #{image.detail}"
      end
    end

    def sheet_line(sheet)
      tiles = sheet.tiles == 1 ? "1 tile" : "#{sheet.tiles} tiles"
      return "Contact sheet of #{tiles}: libvips could not build it: #{sheet.problem}" if sheet.problem

      format("Contact sheet: %s, %d x %d, %s, built in %.2f s", tiles, sheet.width, sheet.height, size(sheet.byte_size), sheet.seconds)
    end

    def verdict(images, failed)
      processed = images.count { |image| image.outcome == :processed }
      if failed.positive? then "Result: libvips could not process #{failed == 1 ? 'one file' : "#{failed} files"} (above)."
      elsif processed.zero? then "Result: libvips was not tried on an image: none could be fetched and read as the file the review approved."
      else "Result: libvips processed #{processed == 1 ? 'the image' : "all #{processed} images"} and the contact sheet."
      end
    end

    def libvips_line
      return "libvips cannot be used on this machine: #{@problem}" if @problem

      "libvips #{Processor.vips.version_string}"
    end

    # The process's peak resident memory where Linux reports it (VmHWM),
    # else its resident memory now, as ps tells it (macOS): that is not the
    # peak, and the line says so.
    def memory_line
      status = File.exist?("/proc/self/status") ? File.read("/proc/self/status") : ""
      peak = status[/^VmHWM:\s*(\d+)\s*kB/, 1]
      return "Peak memory of this process: #{megabytes(peak)} (VmHWM)" if peak

      resident = IO.popen([ "ps", "-o", "rss=", "-p", Process.pid.to_s ], err: File::NULL, &:read).to_s.strip
      return "Memory of this process at the end, not its peak: #{megabytes(resident)} resident (ps)" if resident.match?(/\A\d+\z/)

      "Memory: cannot be measured on this machine."
    rescue SystemCallError, IOError
      "Memory: cannot be measured on this machine."
    end

    def megabytes(kilobytes) = "#{(kilobytes.to_i / 1024.0).round} MB"
    def size(bytes) = ActiveSupport::NumberHelper.number_to_human_size(bytes)

    def without_preparation(listing)
      prepared = PreparedProductSource.find_by(product_id: listing.id, role: "alias")&.prepared_product
      primary = prepared&.supplier_product
      if primary
        return "Listing #{listing.id} is an older listing of prepared product #{prepared.id}, whose images come from listing #{primary.id}: " \
               "PRODUCT=#{primary.id}. Nothing was fetched."
      end

      "Listing #{listing.id} has no prepared product, so the content review has approved none of its images. Nothing was fetched."
    end

    def without_approval(gallery)
      seen = gallery.map(&:status).tally.map { |status, count| "#{count} #{status.tr('_', ' ')}" }.join(", ")
      "The listing has no approved image#{" (#{seen})" if seen.present?}. Nothing was fetched: an image that is not approved is never fetched here."
    end

    def stop(sentence)
      Result.new(lines: [ @heading, sentence, libvips_line ].compact, libvips_failed: @problem.present?)
    end
  end
end
