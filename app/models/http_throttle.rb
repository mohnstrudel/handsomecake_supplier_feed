# One row per remote host; see Http::Throttle.
class HttpThrottle < ApplicationRecord
  validates :host, presence: true, uniqueness: true
end
