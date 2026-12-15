module FeedSettings
  # The takeover (#76; docs/HEROKU_DEPLOYMENT.md, "Taking the settings
  # over"): every value Heroku holds for a setting the page takes and has no
  # value for is copied to the page once, as the page would save the value
  # in effect, through FeedSettings::Save. No value in effect changes: Save
  # refuses a copy that would change one. A value the page would not accept
  # stays in Heroku, and the page says why. Running it again copies what is
  # new and changes nothing else.
  #
  # Owners only (the plan of #76, section 10): an administrator who is not
  # one copies nothing. Where an owner switch is among the values, the
  # password is asked (FeedSettings::Reauth, through Save, with the count of
  # wrong ones the confirmation page shares), and without the right one
  # nothing is copied.
  class Takeover
    Candidate = Data.define(:definition, :text, :reason) do
      delegate :key, :label, :owner?, :personal?, to: :definition

      def ready? = reason.nil?
      def shown = personal? ? "set" : text
    end
    Outcome = Data.define(:copied, :skipped, :stale, :refusal) do
      def stale? = stale
      # The password was wrong or not checked: nothing was copied.
      def refused? = !refusal.nil?
    end

    def initialize(by:, hosts: nil, password: nil)
      @by = by
      @save = Save.new(by: by, hosts: hosts, password: password)
    end

    # Every setting Heroku holds a value for and the page does not, with the
    # text it would be saved as, or why it stays in Heroku.
    def candidates
      Store.fresh do
        Registry.movable.select { |definition| FeedSettings.heroku(definition.key).to_s.strip.present? && Store.value(definition.key).nil? }.map do |definition|
          result = @save.check(definition.key, nil, take_over: true)
          Candidate.new(definition: definition, text: (Save.in_effect(definition) if result.ok?), reason: result.errors.first)
        end
      end
    end

    # The digest of the list a page was shown with.
    def basis(list = candidates) = Save.digest([ "takeover", list.map { |candidate| [ candidate.key, candidate.text, candidate.reason ] } ])

    # Copies what is ready. domain: the shop's domain the page named.
    def call(basis:, domain: nil)
      return Outcome.new(copied: [], skipped: [], stale: false, refusal: nil) unless owner?

      # The password, before the lock and outside the transaction: a wrong
      # one is counted whatever follows.
      owners = candidates.any? { |candidate| candidate.ready? && candidate.owner? }
      if owners && @save.reauth != :ok
        return Outcome.new(copied: [], skipped: [], stale: false, refusal: Reauth.message(@save.reauth))
      end

      copied = []
      skipped = []
      stale = false
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.connection.execute("SELECT pg_advisory_xact_lock(#{Save::LOCK})")
        list = candidates
        stale = !ActiveSupport::SecurityUtils.secure_compare(basis.to_s, basis(list))
        list = [] if stale

        list.each do |candidate|
          next skipped << [ candidate.key, candidate.reason ] unless candidate.ready?
          next skipped << [ candidate.key, Save::OWNER_ONLY ] if candidate.owner? && !owners

          result = @save.take_over(candidate.key, domain: domain)
          result.ok? ? copied << candidate.key : skipped << [ candidate.key, result.message ]
        end
      end
      Outcome.new(copied: copied, skipped: skipped, stale: stale, refusal: nil)
    end

    private

    def owner? = @by.is_a?(AdminUser) && AdminUser.where(id: @by.id, owner: true).exists?
  end
end
