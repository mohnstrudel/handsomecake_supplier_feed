namespace :seal do
  desc "The subscription rules Seal has for the shop, and how many products each holds. Reads only."
  task rules: :environment do
    client = Seal::Client.new
    abort "Seal is not configured. Nothing was sent. Set SEAL_API_TOKEN (Seal app: Settings, General Settings, API). See docs/SHOPIFY.md." unless client.configured?

    begin
      first = client.rules_page(1)
      rules = Seal::Rules.new(client: client).all
    rescue Seal::Error => e
      abort "Seal's rules were not read: #{e.message}"
    end

    directory = Rails.root.join("tmp/seal")
    FileUtils.mkdir_p(directory)
    path = directory.join("rules-#{Time.current.utc.strftime('%Y%m%d-%H%M%S')}.json")
    File.write(path, JSON.pretty_generate(first))

    puts "Seal subscription rules (nothing was changed):"
    rules.each { |rule| puts "  #{rule.id.ljust(10)} #{rule.name.ljust(30)} #{rule.product_ids.size} products listed" }
    puts "  none was recognised in Seal's answer; its keys: #{first.keys.join(', ')}" if rules.empty?
    puts "First page as Seal answered it: #{path}"
  end
end
