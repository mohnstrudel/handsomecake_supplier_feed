module Imports
  module Automation
    # What the scheduled run may write now, for a page to word (the
    # dashboard's mode pill). It reads what the writers read, in their order
    # (Drafts, Activations, Maintenances and Prices check the release, then the
    # shop's name, then an administrator's stop), and the releases through
    # Writer::RELEASES itself, so that a kind of write added later cannot be
    # missing here. It decides nothing: nothing in a run or a writer calls
    # it. Not part of it: the stop for the day after a failed write, which
    # the runs page tells.
    #
    # stage:    the stage in effect ("off" for a value that is no stage)
    # unknown:  that value, cut, where IMPORT_AUTOMATION is not a stage
    # released: the kinds of write the owner released (:draft, :stock, :prices, :activation)
    # held:     why none of them is written now (:shop_not_named, :stopped), or nil
    Mode = Data.define(:stage, :unknown, :released, :held) do
      def self.current
        new(
          stage: FeedSettings.import_automation_stage, unknown: FeedSettings.import_automation_unknown,
          released: Writer::RELEASES.select { |_kind, released| released.call }.keys,
          held: if !FeedSettings.import_automation_shop_named? then :shop_not_named
                elsif AutomationStop.active then :stopped
                end
        )
      end

      def off? = stage == "off"

      # What the scheduled run may write now.
      def writes = held ? [] : released
    end
  end
end
