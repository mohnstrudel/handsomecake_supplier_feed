# Reads the pictures of the shop's compared products on behalf of the button
# "Read the shop's pictures" of the page "Shop inventory" (#165;
# docs/SHOPIFY.md, "The pictures of the comparison"): their addresses by
# queries, with a client built to read, complete or nothing; then each small
# rendition once from the shop's CDN, for its fingerprint (Images::SmallFile).
# It writes shop_pictures and its own reading, and nothing else.
#
# There are many pictures and one small dyno, whose job threads serve
# everything else as well. So the job works in slices of SLICE and queues the
# next one, one picture at a time, behind every other job that waits
# (PRIORITY). A slice belongs to one number (ShopPictureReading#claim!) and
# holds a lock while it works, so that two never read at once. Before it
# works it queues the next number for RESUME_AFTER: if the process ends in
# the middle, by a deploy or a restart, that one goes on where this one
# ended; if not, it finds that it is not its turn any more.
#
# A picture that was not answered is asked for again once all others were
# asked for, some minutes later and ShopPicture::ATTEMPTS times in all. What
# is not answered then stays without an answer, and the next reading asks.
#
# A refusal of the CDN ends the reading (AGENTS.md, rule 7), and so does a
# host that does not answer. What was read is kept, and the next reading,
# which a person starts, goes on from there. Nothing schedules it.
class ShopPicturesJob < ApplicationJob
  # One slice at a time, in whatever process.
  module Lock
    NAMESPACE = 48_220
    def self.hold(&block) = AdvisoryLock.hold(NAMESPACE, 1, &block)
  end

  SLICE = 3.minutes
  RESUME_AFTER = SLICE + 2.minutes
  # Another slice holds the lock: a process that is being ended may still be at its last picture.
  LOOK_AGAIN = 1.minute
  # Solid Queue takes the smallest number first; every other job has 0.
  PRIORITY = 50
  BATCH = Images::SmallFile::COLLECT_EVERY
  # So many slices may set out to read the addresses.
  ADDRESS_TRIES = 3
  UNANSWERED_IN_A_ROW = 10

  NOT_CONFIGURED = "Shopify is not configured: the shop cannot be read. See docs/SHOPIFY.md.".freeze
  OTHER_SHOP = "The shop's domain changed after the reading was asked for. The reading stopped.".freeze
  NOTHING_COMPARED = "There is no older product to read a picture of. Read the shop's inventory first.".freeze
  REFUSED = "Shopify's picture server refused a request (%s), so the reading stopped. What was read is kept. Wait an hour, then start it again: it goes on from there.".freeze
  UNANSWERED = "Shopify's picture server did not answer #{UNANSWERED_IN_A_ROW} requests in a row, so the reading stopped. What was read is kept. Start it again later: it goes on from there.".freeze
  ADDRESSES_BROKE = "The reading of the pictures' addresses was broken off #{ADDRESS_TRIES} times, so it stopped. Whoever runs the application has to look at its log.".freeze
  NO_LIBRARY = "The app cannot open pictures (%s), so nothing was read.".freeze
  BROKE = "The reading broke off with an error of the application. What was read is kept.".freeze

  queue_as :default
  queue_with_priority PRIORITY

  def perform(reading_id, slice = 0)
    reading = ShopPictureReading.find_by(id: reading_id)
    return unless reading&.turn?(slice)

    ended = Lock.hold do |held|
      next :locked unless held

      take_up(reading, slice) && work(reading)
    end
    # Queued once the lock is free, or the next slice would find it taken.
    case ended
    when :locked then again(reading, slice, wait: LOOK_AGAIN)
    when :goes_on then again(reading, slice + 1)
    when ActiveSupport::Duration then again(reading, slice + 1, wait: ended)
    end
  end

  private

  def again(reading, slice, wait: nil)
    self.class.set(**{ wait: wait }.compact).perform_later(reading.id, slice)
    nil
  end

  # The turn and the slice that goes on if this one is cut off, both or neither.
  def take_up(reading, slice)
    reading.class.transaction { reading.claim!(slice) && (again(reading, slice + 1, wait: RESUME_AFTER) || true) }
  end

  # :goes_on where another slice is needed, how long that one waits, or nil.
  def work(reading)
    ends = Time.current + SLICE
    return stop(reading, NOT_CONFIGURED) unless FeedSettings.shopify_configured?
    return stop(reading, OTHER_SHOP) unless reading.shop_domain == FeedSettings.shopify_shop_domain
    problem = Images::Processor.problem and return stop(reading, format(NO_LIBRARY, problem))
    return unless reading.addresses_at || read_addresses(reading)

    read_pictures(reading, ends)
  rescue Shopify::Error => e
    # The message is the application's own sentence, or Shopify's cleaned of credentials (Shopify::Client).
    stop(reading, e.message, error: e)
  rescue StandardError => e
    stop(reading, BROKE, error: e)
    raise
  end

  # Whether the reading goes on.
  def read_addresses(reading)
    return stop(reading, ADDRESSES_BROKE) if reading.slices > ADDRESS_TRIES

    # Then those taken in for their stock that are compared no more: a successor listing is recognised by them (#170).
    ids = Admin::InventoryList.new({}, wait: Admin::InventoryTurn::WAIT_OF_JOB).compared_in_order | ShopProduct.taken_in.order(:id).pluck(:shopify_product_id)
    return stop(reading, NOTHING_COMPARED) if ids.empty?

    kept = reading.keep!(Shopify::Pictures.new(client: Shopify::Client.new).call(ids))
    EventLog.info("shopify.pictures_addressed", reading: reading.id, kept: kept, products: reading.products_count, pictures: reading.pictures_count)
    kept
  end

  # As #work.
  def read_pictures(reading, ends)
    files = Images::SmallFile.of_shop
    unanswered = 0
    loop do
      return unless reading.alive!

      batch = ShopPicture.due.order(:id).limit(BATCH).to_a
      return ask_again(reading, files, ends) if batch.empty?

      batch.each do |picture|
        return :goes_on if Time.current >= ends

        unanswered = read(picture, files) == :unanswered ? unanswered + 1 : 0
        return stop(reading, UNANSWERED) if unanswered >= UNANSWERED_IN_A_ROW
      end
    end
  rescue *Images::SmallFile::REFUSALS => e
    stop(reading, format(REFUSED, e.status ? "HTTP #{e.status}" : e.class.name.demodulize), error: e)
  end

  # Asks for the pictures that were not answered once more, those whose time
  # has come. Many of them in a row again: that is left to the next reading.
  def ask_again(reading, files, ends)
    waiting = ShopPicture.unanswered.order(:read_at, :id)
    unanswered = 0
    waiting.where(read_at: ..ShopPicture::AGAIN_AFTER.ago).to_a.each do |picture|
      return unless reading.alive!
      return :goes_on if Time.current >= ends

      unanswered = read(picture, files) == :unanswered ? unanswered + 1 : 0
      return finish(reading) if unanswered >= UNANSWERED_IN_A_ROW
    end
    first = waiting.pick(:read_at)
    first ? [ first + ShopPicture::AGAIN_AFTER - Time.current, 1 ].max.ceil.seconds : finish(reading)
  end

  # The row says "Interrupted" while its picture is read: one that ends the
  # process is not taken up by the next slice again.
  def read(picture, files)
    picture.update_columns(read_at: Time.current, failure: "Interrupted", attempts: picture.attempts + 1)
    picture.update_columns(fingerprint: files.read(picture.url).fingerprint, failure: nil)
    :read
  rescue *Images::SmallFile::REFUSALS => e
    picture.update_columns(failure: e.class.name)
    raise
  rescue Http::Error, Images::Error => e
    picture.update_columns(failure: e.class.name)
    Images::SmallFile.unanswered?(e) ? :unanswered : :failed
  end

  def finish(reading)
    reading.complete!
    EventLog.info("shopify.pictures_read", reading: reading.id, slices: reading.slices, pictures: reading.pictures_count)
    nil
  end

  def stop(reading, why, error: nil)
    reading.fail!(why, error: error)
    EventLog.error("shopify.pictures_failed", reading: reading.id, error: error&.class&.name)
    nil
  end
end
