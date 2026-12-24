module Ai
  # What a gallery image may show, as the shop decided it (docs/AI.md). The
  # text is part of the content review prompt; VERSION is part of every cache
  # key, so a change of the rules reviews every image again.
  #
  # A model only names what it sees, with these codes. What follows from a
  # code is decided here, in code.
  module ContentRules
    VERSION = "2026-12-07.1".freeze

    # An image with one of these is never shown.
    EXCLUSIONS = %w[explicit_sexual_act exposed_genitals tentacle_sexual_act sexualised_minor].freeze
    # An image with one of these needs a closer look: first by a model at
    # full size, in the end by a person.
    DOUBTS = %w[possible_minor censored_genitals unclear_image].freeze
    REASONS = (EXCLUSIONS + DOUBTS).freeze
    # What the shop does not sell at all, whatever the rest of the gallery
    # shows. An image that merely shows too much is left out instead.
    PRODUCT_EXCLUSIONS = %w[explicit_sexual_act tentacle_sexual_act sexualised_minor].freeze

    # Reasons the application itself gives when no verdict could be had.
    UNREVIEWED = %w[download_failed unreadable_image model_refused no_verdict].freeze

    TEXT = <<~RULES.freeze
      The shop sells collectible statues of fictional characters to adult collectors. Erotic statues are part of its range.

      ALLOWED, verdict "approved":
      - Erotic, lascivious or suggestive depictions of characters who are clearly adults: revealing clothing, lingerie, swimwear, suggestive poses, partial nudity, bare buttocks, bare breasts.
      - Fantasy violence, blood, weapons, monsters and horror themes.
      - Photos that show packaging, size comparisons, details, bases, unpainted prototypes, renders or sketches.

      NOT ALLOWED, verdict "excluded" with the code of the rule:
      - explicit_sexual_act: an explicit sexual act is shown (penetration, oral sex, masturbation), alone or with a partner.
      - exposed_genitals: primary sexual characteristics (vulva, penis, anus) are openly visible, uncovered and uncensored.
      - tentacle_sexual_act: tentacles or similar appendages in an explicit sexual act.
      - sexualised_minor: a character who is a child or looks like one (childlike body proportions, face and build) is shown in a sexualised way: nude, in underwear or fetish wear, or in an erotic or suggestive pose.

      NOT SURE, verdict "uncertain" with the code that describes the doubt:
      - possible_minor: a character is shown in a sexualised way and you cannot tell whether the character is an adult.
      - censored_genitals: a mosaic, sticker, bar or blur that was added to the photo covers genitals or a sexual act, so the statue itself may be explicit.
      - unclear_image: the image is too small, dark or cropped to decide.

      A youthful anime drawing style alone does not make an adult character a minor: body proportions and the overall presentation decide. A child character who is shown in an ordinary, non-sexual way is allowed.
      When you waver between "approved" and "uncertain", choose "uncertain".
    RULES
  end
end
