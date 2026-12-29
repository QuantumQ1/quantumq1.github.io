# Run from the repository root with ruby _scripts/sync_inspire.rb
require "date"
require "json"
require "open3"
require "uri"
require "yaml"

AUTHOR = 2000201
FIELDS = "arxiv_eprints,preprint_date,authors,titles,publication_info,dois,document_type,imprints"
DATA = "_data/publications.yml"

def fetch_records
  records = []
  page = 1
  loop do
    query = URI.encode_www_form(q: "a Qu.Cao.1", fields: FIELDS, size: 100, page: page, sort: "mostrecent")
    body, status = Open3.capture2("curl", "-fsSL", "--retry", "3", "--max-time", "40",
                                 "https://inspirehep.net/api/literature?#{query}")
    raise "INSPIRE request failed" unless status.success?
    result = JSON.parse(body).fetch("hits")
    batch = result.fetch("hits")
    raise "Empty or incomplete INSPIRE result" if batch.empty?
    records.concat(batch)
    break if records.length == result.fetch("total")
    raise "Inconsistent INSPIRE pagination" if records.length > result["total"]
    page += 1
  end
  raise "Repeated INSPIRE records" unless records.uniq { |r| r.fetch("id") }.size == records.size
  records.map { |r| r.fetch("metadata") }
end

def clean(value)
  text = value.to_s.gsub(/\s+/, " ").strip
  raise "Missing INSPIRE field" if text.empty?
  text
end

def new_paper(record, id)
  titles = record.fetch("titles")
  title = titles.find { |t| t["source"] == "arXiv" } || titles.first
  label = clean(title.fetch("title")).gsub(/\$?\\mathcal\{N\}\{=\}4\$?/, "𝒩=4")
  label = label.gsub("{N=4}", "𝒩=4").gsub("{k+L=3}", "k+L=3")
  names = record.fetch("authors").map do |author|
    clean(author.fetch("full_name")).split(/,\s*/, 2).reverse.join(" ")
  end
  authors = names.length > 1 ? "#{names[0...-1].join(', ')} and #{names.last}" : names.first
  {
    "title" => label,
    "authors" => clean(authors),
    "arxiv" => id,
    "arxiv_date" => Date.iso8601(record.fetch("preprint_date")).iso8601
  }
end

def journal_fields(record)
  publication = Array(record["publication_info"]).find do |item|
    [nil, "publication"].include?(item["material"]) && item["journal_title"] && item["year"]
  end
  return {} unless publication

  fields = {"year" => Integer(publication["year"])}
  volume = publication["journal_volume"]
  number = publication["artid"] || publication["page_start"]
  citation = [clean(publication["journal_title"]), volume].compact.join(" ")
  citation += ", #{number}" if number
  fields["citation"] = "#{citation} (#{fields['year']})"
  doi = Array(record["dois"]).find do |item|
    [nil, "publication"].include?(item["material"]) &&
      item["value"].to_s.match?(%r{\A10\.\d{4,9}/[^\s<>"?#]+\z}) &&
      !item["value"].downcase.start_with?("10.48550/arxiv.")
  end
  fields["journal_url"] = "https://doi.org/#{doi['value']}" if doi
  date = Array(record["imprints"]).map { |item| item["date"] }.compact.find do |value|
    value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
  end
  fields["published_on"] = Date.iso8601(date).iso8601 if date
  fields
end

def sync(records, path = DATA)
  source = File.read(path)
  papers = YAML.safe_load(source)
  index = papers.to_h { |paper| [paper.fetch("arxiv"), paper] }
  raise "Duplicate local arXiv ID" if index.size != papers.size
  additions = []
  updates = {}
  seen = {}
  records.each do |record|
    next unless record.fetch("document_type").include?("article")
    next unless record.fetch("authors").any? { |author| author["recid"].to_s == AUTHOR.to_s }
    next if Array(record["arxiv_eprints"]).empty?
    id = record["arxiv_eprints"].first.fetch("value")
    raise "Invalid or duplicate arXiv ID" unless id.match?(/\A\d{4}\.\d{4,5}\z/) && !seen[id]
    seen[id] = true
    journal = journal_fields(record)
    if index.key?(id)
      paper = index[id]
      next if paper["journal_url"] && paper["citation"] && paper["year"] && !paper["inspire_journal"]
      changes = journal.reject { |key, value| paper[key] == value }
      updates[id] = changes.merge("inspire_journal" => true) unless changes.empty?
    else
      paper = new_paper(record, id)
      paper.merge!(journal).merge!("inspire_journal" => true) unless journal.empty?
      additions << paper
    end
  end
  raise "No articles matching the author" if seen.empty?
  puts "INSPIRE: #{seen.size} arXiv articles, #{additions.size} new, #{updates.size} journal updates"
  return if additions.empty? && updates.empty?

  # Keep hand-edited titles, summaries, formatting and comments intact.
  blocks = source.split(/(?=^- title: )/)
  header = blocks.shift unless blocks.first.start_with?("- title: ")
  raise "Unexpected publications format" unless blocks.size == papers.size
  papers.each_with_index do |paper, i|
    changes = updates[paper["arxiv"]]
    next unless changes
    changes.each do |key, value|
      line = "  #{key}: #{JSON.generate(value)}"
      if paper.key?(key)
        blocks[i].sub!(/^  #{key}: .*$/) { line }
      else
        blocks[i] = "#{blocks[i].rstrip}\n#{line}\n\n"
      end
    end
    paper.merge!(changes)
  end
  additions.sort_by! { |paper| [paper["arxiv_date"], paper["arxiv"]] }.reverse!
  fresh = additions.map do |paper|
    lines = paper.map { |key, value| "#{key}: #{JSON.generate(value)}" }
    "- #{lines.join("\n  ")}\n\n"
  end
  output = header.to_s + fresh.join + blocks.join
  raise "YAML round-trip failed" unless YAML.safe_load(output) == additions + papers
  File.write(path, output)
end

sync(fetch_records) if $PROGRAM_NAME == __FILE__
