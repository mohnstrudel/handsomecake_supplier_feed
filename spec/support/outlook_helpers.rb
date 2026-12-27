# Ready products that are not in the shop, and the settings with which the
# scheduled run creates such products by itself, against the stand-in shop
# only: for what the lists say of them (Admin::ShopOutlook, #158).
module OutlookHelpers
  # The stage drafts, the shop named and a first day in the past; read anew
  # by a reader or a request inside the block.
  def while_creating_drafts(**changes, &block)
    settings = { "IMPORT_AUTOMATION" => "drafts", "IMPORT_AUTOMATION_SINCE" => "2000-01-01", "IMPORT_AUTOMATION_SHOP" => ShopifyHelpers::SHOP, "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP }
    with_environment(settings.merge(changes.transform_keys(&:to_s)), &block)
  end

  # Prepared, with a listing the feed first saw yesterday, and by default
  # with a dry run of the scheduled run that would create it.
  def ready_unlinked(title = nil, first_seen: 1.day.ago, dry_run: true, **attributes)
    listing = attributes.delete(:listing) || create(:product, :published, first_seen_at: first_seen, **{ original_title: title }.compact)
    prepared = create(:prepared_product, supplier_product: listing, state: "ready", eligibility: "eligible", **{ title: title }.compact, **attributes)
    create(:prepared_variant, prepared_product: prepared)
    read_by_run(prepared) if dry_run
    prepared
  end

  # What a dry run recorded; by the scheduled run a minute ago, would create.
  def read_by_run(prepared, by: Imports::Automation::BY, at: 1.minute.ago, dry_run: true, status: "planned", action: "create", noted: [], blocked: [])
    problems = Array(noted).map { |code| { "code" => code, "detail" => "…", "blocks" => false } } + Array(blocked).map { |code| { "code" => code, "detail" => "…", "blocks" => true } }
    status = "blocked" if Array(blocked).any?
    prepared.shop_pushes.create!(dry_run: dry_run, status: status, action: action, started_by: by, problems: problems, created_at: at, updated_at: at, finished_at: at,
                                 steps: status == "planned" ? [ { "name" => "create_product", "status" => "planned", "operation" => "CreateProduct" } ] : [])
  end
end

RSpec.configure { |config| config.include OutlookHelpers }
