# Gives one franchise its entry in the shop, after a person pressed the
# button of the page "Franchises" that names the franchise and the shop
# (#115; owner, 2026-12-23: "nach dem Confirm soll ein Push an Shopify
# erfolgen"; docs/SHOPIFY.md, "A franchise's entry"). It is the fourth place
# a client that may write is built, beside the task shopify:push,
# ShopPushJob and the scheduled run's writer (AGENTS.md), and the only one
# for this write: one metaobjectCreate, sent once, and no Seal client.
#
# Everything the write rests on is checked again when the job runs, not
# only when it was asked for: the switch (SHOPIFY_ADMIN_PUSH_ENABLED), who
# asked (an administrator who still is one), which franchise (confirmed,
# without an entry, and still called what the button named) and which shop
# (the domain the button named is the one configured now). What fails is
# recorded as a blocked attempt, and nothing is sent, not even a query.
# What is read and sent then is Franchises::ShopEntry's, under its lock.
#
# An attempt is taken up once (FranchisePush#claim!): a job that runs
# again, because a worker stopped and Solid Queue handed it back, sends
# nothing. It is never retried: an attempt that broke ends as it stands,
# "unknown" where the creation had left this process, and a person asks
# again, which reads the shop before anything is sent.
class FranchisePushJob < ApplicationJob
  queue_as :default

  NOT_RELEASED = "Pushes from the admin interface are not released (SHOPIFY_ADMIN_PUSH_ENABLED). Nothing was sent.".freeze
  BROKE = "The attempt broke off (%s).".freeze

  def perform(push_id)
    push = FranchisePush.find_by(id: push_id) or return
    return unless push.claim!

    finish(push, write(push))
  rescue StandardError => e
    # Nothing is sent again: the attempt is over, with what is known of it.
    finish(push, broken(e)) if push&.started_at && !push.finished?
    raise
  end

  private

  def write(push)
    franchise = push.franchise
    by = push.requested_by
    confirmation = Shopify::WriteConfirmation.new(by: by, franchise: confirmable(push, franchise)&.id, shop: push.shop_domain)
    reason = refusal(push, franchise, confirmation)
    return Franchises::ShopEntry.result("blocked", reason) if reason

    # Built here, for this request only, once all of it was said again.
    confirmed = FeedSettings.shopify_admin_push_enabled? && admin?(by) && confirmation.confirmed?
    @entry = Franchises::ShopEntry.new(client: Shopify::Client.new(allow_mutations: confirmed))
    @entry.call(franchise, shown: push.shown_ids)
  end

  # The franchise the button named, while it is still what the person
  # confirmed: in the directory, confirmed, without an entry, under that name.
  def confirmable(push, franchise)
    franchise if franchise&.confirmed? && franchise.shopify_metaobject_id.blank? && franchise.name == push.franchise_name
  end

  # A sentence when the write may not go ahead; nil when it may.
  def refusal(push, franchise, confirmation)
    return NOT_RELEASED unless FeedSettings.shopify_admin_push_enabled?
    return "#{push.requested_by} is not an administrator (any more). Nothing was sent." unless admin?(push.requested_by)

    case confirmation.missing
    when :name then "The request names no one who asked for it. Nothing was sent."
    when :franchise then not_confirmable(push, franchise)
    when :shop then "The creation was confirmed for #{push.shop_domain}, and the shop configured now is #{confirmation.domain || 'none'}. Nothing was sent."
    end
  end

  def not_confirmable(push, franchise)
    name = push.franchise_name
    if franchise.nil? then "\"#{name}\" is no longer a franchise of the directory. Nothing was sent."
    elsif !franchise.confirmed? then "\"#{name}\" is not confirmed. Nothing was sent."
    elsif franchise.shopify_metaobject_id.present? then "\"#{franchise.name}\" has its entry in the shop already (#{franchise.shopify_metaobject_id}). Nothing was sent."
    else "\"#{name}\" was renamed to \"#{franchise.name}\" since the button was pressed, which named \"#{name}\". Nothing was sent: look at the row again."
    end
  end

  def admin?(email) = email.present? && AdminUser.exists?(email: email)

  def broken(error)
    reason = format(BROKE, error.class.name)
    return Franchises::ShopEntry.result("failed", "#{reason} Nothing was sent.") unless @entry&.sent?

    Franchises::ShopEntry.result("unknown", "#{reason} The creation had been sent: whether the shop created the entry is not known here. #{Franchises::ShopEntry::LOOK}")
  end

  def finish(push, result)
    push.finish!(result)
    EventLog.info("franchise.entry", push: push.id, franchise: push.franchise_id, status: result.status)
  end
end
