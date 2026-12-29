# Products of the shop whose pre-order closed, or whose listing in stock is
# gone or discontinued (#68), and new listings in stock,
# as the import keeps them (docs/IMPORT.md, "A successor listing"). Built
# from rows, without a preparation: for the specs of the rule, the evidence
# and the decisions. A photo is a file's name: its SHA-256 is that of the
# name, its visual fingerprint the stand-in's (FakeWorkspace.fingerprint)
# unless one is stated.
module SuccessorHelpers
  VARIANT = { key: "default", scale: "1:6", edition: "Regular" }.freeze

  # closed: :delisted, :discontinued or :out_of_stock; in_shop: whether the
  # prepared product has a product of the shop.
  def closed_preorder(supplier:, studio: "Singularity Studio", character: "Messmer", title: "【PRE-ORDER】Singularity Studio Messmer with LED",
                      variants: [ VARIANT ], files: %w[front back side], prints: {}, closed: :delisted, in_shop: true, **attributes)
    listing = create(
      :product, :published, supplier: supplier, original_title: title, studio: studio, character: character,
      availability: closed == :delisted ? "discontinued" : closed.to_s, delisted_at: (2.days.ago if closed == :delisted)
    )
    prepared = create(:prepared_product, supplier_product: listing, studio: studio, character: character, title: "#{character} | 1:6 Resin Statue | by #{studio}", **attributes)
    shop = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{70_000 + prepared.id}", origin: "created", linked_by: "owner@example.com") if in_shop
    variants.each_with_index do |spec, index|
      variant = listing_variant(prepared, listing, spec, index)
      next unless shop

      shop.shop_variants.create!(
        prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{80_000 + variant.id}",
        inventory_item_id: "gid://shopify/InventoryItem/#{90_000 + variant.id}", basis: "created", sku: variant.sku
      )
    end
    gallery(prepared, listing, files, prints)
    prepared.reload
  end

  # A product of the shop whose listing was in stock and closed (#68):
  # closed is :delisted (gone), :discontinued or :out_of_stock, with the
  # change the synchronisation records (a "delisted" change, or one of the
  # availability, from "in_stock").
  def closed_in_stock(supplier:, title: "【IN STOCK】Singularity Studio Messmer with LED", closed: :delisted, **options)
    prepared = closed_preorder(supplier: supplier, title: title, closed: closed, **options)
    listing = prepared.supplier_product
    if closed == :delisted
      create(:product_change, product: listing, change_type: "delisted", field_name: "delisted_at", previous_value: { "availability" => "in_stock" }, new_value: {})
    else
      create(:product_change, product: listing, change_type: "availability_change", field_name: "availability", previous_value: "in_stock", new_value: closed.to_s)
    end
    prepared
  end

  # A product the shop had, taken in for its stock with a listing whose
  # pre-order then closes (#170), by the decision that takes one in: nothing
  # of it is prepared. variants: { the shop's SKU => the options of the
  # listing's variant it is paired with }; pictures: the photos the shop
  # shows, saved again (.saved_again), nil for one whose fingerprint is not
  # read. closed: nil leaves the pre-order open.
  def taken_in_with_preorder(supplier:, name: "Mira", number: 1, title: "【PRE-ORDER】Nimbus Studio 1:6 #{name}", variants: { name.downcase => {} }, pictures: %w[front back side], closed: :discontinued, **listing)
    listing = create(:product, :published, supplier: supplier, original_title: title, studio: "Nimbus Studio", character: name, scale: "1:6", availability: "preorder", last_scraped_at: 1.hour.ago, **listing)
    variants.values.each_with_index { |options, index| create(:product_variant, product: listing, variant_key: "old-#{index}", name: options.values.join(" / ").presence || "Default", options: options, position: index) }
    prepared = Imports::Intake.call(listing)
    id = "gid://shopify/Product/#{number}"
    pairs = variants.keys.each_with_index.map { |sku, index| { id: "gid://shopify/ProductVariant/#{(number * 100) + index}", item: "gid://shopify/InventoryItem/#{(number * 100) + index}", sku: sku, key: "old-#{index}" } }
    Imports::Decisions.new(prepared, by: "owner@example.com").take_in_for_stock(id, title: "Made-up Saga - #{name} | by Nimbus Studio", pairs: pairs)
    shop_pictures_of(id, pictures)
    close_listing(prepared, closed) if closed
    prepared.reload
  end

  def shop_pictures_of(id, files)
    files.each_with_index do |file, index|
      ShopPicture.create!(shopify_product_id: id, media_id: "gid://shopify/MediaImage/#{id[/\d+\z/]}#{index}", position: index + 1, url: shop_picture_url("#{id[/\d+\z/]}-#{index}"), fingerprint: file && saved_again(file).to_s, read_at: (Time.current if file))
    end
  end

  # What a reading of the listing leaves: "discontinued" or "out_of_stock", or gone after the "not found" answers.
  def close_listing(prepared, closed = :discontinued)
    listing = prepared.supplier_product
    was = listing.availability
    listing.update!(availability: closed == :delisted ? "discontinued" : closed.to_s, delisted_at: (Time.current if closed == :delisted))
    create(:product_change, product: listing, change_type: "availability_change", field_name: "availability", previous_value: was, new_value: listing.availability)
  end

  # The in-stock listing the pre-order of .taken_in_with_preorder returns as, prepared as far as the rule reads it.
  def returned_in_stock(supplier:, name: "Mira", title: "【IN STOCK】Nimbus Studio #{name} 1/6", **options)
    new_listing(supplier: supplier, studio: "Nimbus Studio", character: name, title: title, **options)
  end

  # A new listing in stock and its prepared product, with active variants
  # and approved photos. Its default title does not name the character and
  # leaves the same words as closed_preorder's: the title says nothing, and
  # the photos and the model decide as in #20.
  def new_listing(supplier:, studio: "Singularity Studio", character: "Messmer", title: "【IN STOCK】Singularity Studio with LED",
                  variants: [ VARIANT ], files: %w[front back side], prints: {}, availability: "in_stock", **attributes)
    listing = create(:product, :published, supplier: supplier, original_title: title, studio: studio, character: character, availability: availability)
    prepared = create(:prepared_product, supplier_product: listing, **attributes)
    variants.each_with_index { |spec, index| listing_variant(prepared, listing, spec, index) }
    gallery(prepared, listing, files, prints)
    prepared.reload
  end

  def listing_variant(prepared, listing, spec, index)
    supplier_variant = create(:product_variant, product: listing, variant_key: spec[:key], position: index, scale: spec[:scale], name: spec[:edition].to_s, options: spec.fetch(:options, {}))
    variant = create(
      :prepared_variant, prepared_product: prepared, variant_key: spec[:key], scale: spec[:scale], edition: spec[:edition], color: spec[:color],
      position: index, status: spec.fetch(:status, "active"), sku: spec[:sku]
    )
    variant.sources.create!(product_variant: supplier_variant, role: "base")
    variant
  end

  def gallery(prepared, listing, files, prints = {})
    files.each_with_index do |file, index|
      sha256 = photo_sha(file)
      image = create(:product_image, product: listing, position: index, sha256: sha256, sha256_at: Time.current)
      print = prints.fetch(file) { FakeWorkspace.fingerprint(sha256) }
      create(:prepared_image, prepared_product: prepared, product_image: image, position: index, sha256: sha256, visual_hash: print&.to_s)
    end
  end

  def photo_sha(file) = Digest::SHA256.hexdigest(file.to_s)

  # A fingerprint alike to the stand-in's of the file, as of a photo saved
  # again: a few bits and colour values apart.
  def saved_again(file, bits: 2)
    print = FakeWorkspace.fingerprint(photo_sha(file))
    flipped = (0...bits).reduce(print.bits) { |value, bit| value ^ (1 << (20 + bit)) }
    Images::Fingerprint.new(version: print.version, bits: flipped, tone: print.tone.map { |value| [ value + 3, 255 ].min })
  end
end

RSpec.configure { |config| config.include SuccessorHelpers }
