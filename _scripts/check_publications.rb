require "yaml"

root = ARGV.first || "_site"
papers = YAML.safe_load(File.read("_data/publications.yml"))
since = YAML.safe_load(File.read("_config.yml")).fetch("recent_articles_since")
recent = papers.select { |p| p["arxiv_date"] && p["arxiv_date"] >= since }
published = papers.select { |p| p["citation"] }
raise "Empty bibliography" if recent.empty? || published.empty?

["", "cn"].each do |lang|
  home = File.read(File.join(root, lang, "index.html"))
  page = File.read(File.join(root, lang, "publications/index.html"))
  news = home.partition('id="group-updates"').last.partition("</section>").first
  months = news.scan(/id="news-(\d{4}-\d{2})"[^>]*>(.*?)<\/ul>/m).to_h
  recent.each do |paper|
    id = paper.fetch("arxiv")
    raise "Missing recent paper #{id}" unless page.include?(%Q(id="recent-arxiv-#{id}"))
    month = paper.fetch("arxiv_date")[0, 7]
    raise "Missing news for #{id} in #{month}" unless months.fetch(month, "").include?(%Q(href="https://arxiv.org/abs/#{id}"))
  end
  published.each do |paper|
    id = paper.fetch("arxiv")
    raise "Missing journal entry #{id}" unless page.include?(%Q(id="arxiv-#{id}"))
  end
end
puts "Both languages verified: #{recent.size} recent papers, #{published.size} published"
