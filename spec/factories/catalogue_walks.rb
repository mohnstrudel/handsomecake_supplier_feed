# The walks of the supplier's catalogue and their cards (#114, part 2).
FactoryBot.define do
  factory :catalog_walk do
    supplier
    status { "open" }
    started_by { "spec" }
    started_at { 2.hours.ago }
    start_url { "#{supplier.base_url}/shop-all/?sort=newest" }

    # Complete, and able to bear "not on the catalogue": told how many
    # listings there are.
    trait :complete do
      status { "complete" }
      completed_at { 1.hour.ago }
      stated_total { 100 }
      cards_seen { 100 }
      known_not_seen { 0 }
      dates_out_of_order { 0 }
    end

    trait :blocked do
      status { "blocked" }
      blocked_at { 1.hour.ago }
      last_error { "Http::BlockedError" }
      last_error_at { 1.hour.ago }
    end

    trait :stopped do
      status { "stopped" }
      stopped_by { "spec" }
      stopped_at { 1.hour.ago }
    end
  end

  factory :catalog_card do
    transient { walk { association(:catalog_walk, :complete) } }

    supplier { walk.supplier }
    sequence(:external_id) { |n| (20_000 + n).to_s }
    url { "#{supplier.base_url}/card-#{external_id}/" }
    title { "【PRE-ORDER】Stand-in Studio Figure #{external_id}" }
    first_seen_walk { walk }
    last_seen_walk { walk }
    last_complete_walk { walk.complete? ? walk : nil }
    last_seen_at { walk.completed_at || walk.started_at }
    # A card is made when a walk first keeps it.
    created_at { last_seen_at }
  end
end
