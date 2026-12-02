#!/usr/bin/env ruby

# RssPlugin -- oddb.org -- 18.03.2013 -- yasaka@ywesee.com
# RssPlugin -- oddb.org -- 16.08.2007 -- hwyss@ywesee.com

require "date"
require "json"
require "uri"
require "plugin/plugin"
require "util/logfile"
require "custom/lookandfeelbase"
require "view/rss/price_cut"
require "view/rss/price_rise"
require "view/rss/sl_introduction"
require "view/rss/swissmedic"
require "mechanize"

module ODDB
  class RssPlugin < Plugin
    SWISSMEDIC_HOST = "https://www.swissmedic.ch"

    # Swissmedic hat seine Website am 01.12.2026 umgebaut. Der alte Baum
    # /swissmedic/<lang>/home/... ist vollstaendig weg (404), und die neuen
    # Pfade sind in allen vier Sprachen gleich - nur das Sprachkuerzel
    # wechselt, waehrend vorher jede Sprache ihren eigenen Pfad hatte.
    RSS_PATHS = {
      # Seit 02.12.2026: Swissmedic hatte die Rubrik am Morgen entfernt und
      # sie auf unsere Nachfrage unter "Heilmittelsicherheit" ->
      # "Arzneimittelsicherheit" -> "DHPC" wieder aufgeschaltet (Antwort von
      # Pia Stadelmann, Fall 79942). Die Kategorie-UUID blieb dieselbe.
      hpc: "/product-safety/pharmacovigilance/dhpc.html",
      recall: "/product-safety/medicines-market-surveillance/batch-recalls-human-medicines.html"
    }
    RSS_URLS = LookandfeelBase::DICTIONARIES.keys.each_with_object({}) { |lang, alle|
      alle[lang.to_sym] = RSS_PATHS.each_with_object({}) { |(type, path), je_typ|
        # Die Seite, auf der ein Mensch die Liste liest. Die Eintraege holt
        # der Import nicht mehr von hier, sondern aus der Nachrichten-API -
        # siehe NEWS_API.
        je_typ[type] = {human: "#{SWISSMEDIC_HOST}/#{lang}#{path}"}
      }
    }


    # **Die Nachrichten-API des neuen Swissmedic-CMS.**
    #
    # Mit dem Umbau vom 01.12.2026 stehen die Eintraege nicht mehr im
    # Server-HTML: die Seite liefert eine leere Huelle
    # (`<div data-vue-app="news-overview">`) und daneben einen JSON-Block
    # (`<script type="application/json" data-vue-bootstrap=...>`) mit den
    # props der Vue-Komponente - darunter die **Kategorie-UUID**. Die
    # Komponente ruft damit
    #
    #   /.rest/news/v1?lang=<de|fr|it|en>&limit=<n>&offset=<n>&categories=<uuid>
    #
    # und bekommt `{"results": [...], "metadata": {page, perPage, pages, total}}`.
    # Je Treffer: `title`, `subline`, `link` (relativ), `lastModificationDate`
    # (ISO), `categories`, `id`. Gefunden im Bundle
    # /.resources/foundation/webResources/assets/mount-DFB3_ba0.js, das die
    # Komponente `news-overview` nachlaedt.
    #
    # Die UUIDs stehen in den props der jeweiligen Seite und sind
    # sprachunabhaengig (die Sprache waehlt der `lang`-Parameter).
    #
    # **Sie sind aber nicht bestaendig.** Am 02.12.2026, einen Tag nach dem
    # Umbau, gab `d5a4246e-...` ("DHPC/HPC") 0 Eintraege bei `total: 0`: die
    # Kategorie existierte nicht mehr, die Seite dazu antwortete in allen
    # drei Sprachen 404 (Archivseite inklusive), und im ganzen
    # Nachrichtenbestand (719 Eintraege) standen nur noch die
    # **tiermedizinischen** HPC unter `Tierarzneimittel`. `Chargenrueckrufe`
    # behielt seine UUID und lief weiter. Deshalb steht hier neben der UUID
    # der **Name**: findet die UUID nichts, sucht `resolve_category` die
    # Kategorie beim Namen (siehe `news_categories_by_name`) und nimmt die
    # neue UUID, sobald Swissmedic die Kategorie wieder anlegt - ohne
    # Codeaenderung. Gibt es auch den Namen nicht, wirft
    # `update_swissmedic_feed` und nennt die Kategorien, die es gibt.
    NEWS_API = "#{SWISSMEDIC_HOST}/.rest/news/v1"
    NEWS_CATEGORIES = {
      hpc: {uuid: "d5a4246e-a362-48e6-acb1-4fe10c2b560a", name: "DHPC/HPC"},
      recall: {uuid: "b7456a07-1cd1-4387-b39c-7cde82a2ab0d", name: "Chargenrückrufe"}
    }
    NEWS_PAGE_LIMIT = 100
    # Obergrenze, und zwar ausdruecklich: hier stand bis zum 01.12.2026 ein
    # `while true`, dessen Abbruch an einem **Text** auf der Seite hing
    # ("Keine Resultate", von Swissmedic im Januar 2019 in "Keine
    # Ergebnisse" umbenannt, worauf der Import nicht fertig lief). Eine
    # Schleife ueber eine Fremdquelle braucht eine Zahl, kein Stichwort.
    NEWS_MAX_PAGES = 20

    # Held only "just-medical" until that flavor was retired in August 2026 -
    # it produced no files and served no requests. generate_flavored_rss is a
    # no-op while this is empty; add a flavor here to rewrite /gcc/ links in
    # the generated feeds for it.
    FLAVORED_RSS = %w[]
    attr_reader :report
    def initialize(app)
      super
      @report = {}
      @downloaded_urls = {}
    end

    def report
      lines = []
      @report.each_pair do |name, count|
        lines << sprintf("%-32s %3i", "#{name}:", count)
      end
      lines.join("\n")
    end

    def sort_packages(packages)
      packages.sort_by { |pac|
        time = pac.price_public.valid_from
        [-time.year, -time.month, -time.day, pac]
      }
    end

    def compose_oddb_link(url)
      content = Nokogiri::HTML(fetch_with_http(url))
      current_lang = @lang || "de"
      description = ""
      content.xpath(".//td").each do |elem|
        if matched = /^(\d{2})([‘']*)(\d{3})\s*$/.match(elem.text)
          number_str = matched[0]
          number_int = matched[0] + matched[2]
          oddb_link = "#{root_url}/#{current_lang}/gcc/show/reg/#{number_int}"
          # LookandfeelBase::DICTIONARIES['de'][:iksnr]
          description = "<a href='#{oddb_link}' target='_blank'>#{LookandfeelBase::DICTIONARIES[current_lang][:iksnr]} #{number_str}</a>"
        end
      end
      description
    end

    # Die Adresse eines Abrufs der Nachrichten-API. Ohne `uuid` ungefiltert -
    # so kommt man an die Kategorien, die es gerade gibt.
    def news_url(uuid, lang, offset, limit = NEWS_PAGE_LIMIT)
      felder = [["lang", lang], ["limit", limit], ["offset", offset]]
      felder << ["categories", uuid] if uuid
      "#{NEWS_API}?#{URI.encode_www_form(felder)}"
    end

    # Name -> UUID aller Kategorien, die die API gerade kennt. Einen
    # Endpunkt dafuer gibt es nicht, aber jeder Treffer nennt seine
    # Kategorien, also baut ein ungefilterter Abruf die Liste. Eine Seite
    # genuegt dafuer in der Praxis; sie deckte am 02.12.2026 18 Kategorien ab.
    def news_categories_by_name(lang = "de")
      @news_categories_by_name ||= begin
        answer = JSON.parse(fetch_with_http(news_url(nil, lang, 0)))
        (answer["results"] || []).each_with_object({}) { |result, map|
          (result["categories"] || []).each { |category|
            map[category["name"]] = category["uuid"]
          }
        }
      end
    end

    # Die UUID, mit der abgefragt wird. Normalfall: die aus
    # NEWS_CATEGORIES. Gibt die nichts her, wird die Kategorie beim Namen
    # gesucht - so faengt der Lauf einen UUID-Wechsel von selbst auf.
    def resolve_category(type, lang)
      kategorie = NEWS_CATEGORIES[type]
      return nil unless kategorie
      uuid = kategorie[:uuid]
      probe = JSON.parse(fetch_with_http(news_url(uuid, lang, 0, 1)))
      return uuid if probe.dig("metadata", "total").to_i > 0
      gefunden = news_categories_by_name(lang)[kategorie[:name]]
      if gefunden && gefunden != uuid
        LogFile.append("oddb/debug",
          " resolve_category #{type}: #{kategorie[:name]} hat jetzt die UUID " \
          "#{gefunden} statt #{uuid} - NEWS_CATEGORIES nachziehen", Time.now.utc)
        return gefunden
      end
      uuid
    end

    # Einen API-Treffer in die Form bringen, die View::Rss::Swissmedic
    # erwartet: :link, :title, :date, :description.
    #
    # Das Datum kommt als ISO (`2026-11-04`) und geht als `%d.%m.%Y`
    # weiter - so stand es auch vorher im Feed, und die Leser sollen vom
    # Quellenwechsel nichts merken.
    #
    # Die Beschreibung bleibt `<Verweis auf oddb> <br> <Untertitel>`.
    # compose_oddb_link holt dafuer die Detailseite und sucht die
    # Zulassungsnummer in deren Tabelle - das geht nach dem Umbau
    # unveraendert, die Detailseiten liefern ihre Tabelle serverseitig
    # ("Zulassungsnummer" / "65337").
    def news_entry(result, count = false)
      entry = {}
      entry[:link] = SWISSMEDIC_HOST + result["link"].to_s
      entry[:title] = result["title"].to_s
      @downloaded_urls[entry[:link]] = true
      @current_issue_count ||= 0
      @new_entry_count ||= 0
      date = begin
        Date.parse(result["lastModificationDate"].to_s)
      rescue
        nil
      end
      entry[:date] = date ? date.strftime("%d.%m.%Y") : ""
      entry[:description] = [compose_oddb_link(entry[:link]), result["subline"].to_s]
        .reject { |part| part.to_s.empty? }.join("<br>")
      if count && date
        @current_issue_count += 1 if date.year == @@today.year && date.month == @@today.month
        if @app.rss_updates[@name] && date >= @app.rss_updates[@name].first
          @new_entry_count += 1
          LogFile.append("oddb/debug", " rss adding new entry: #{date} #{entry[:title]}", Time.now.utc)
        end
      end
      entry
    end

    # Alle Eintraege einer Kategorie, je Sprache, ueber die Nachrichten-API.
    #
    # Vorher wurde die Uebersichtsseite gelesen und ueber
    # `div[@class='row']` geparst; diese Zeilen liefert das neue CMS nicht
    # mehr. Geblaettert wird jetzt ueber `offset` und `metadata.total`, mit
    # NEWS_MAX_PAGES als harter Obergrenze.
    def swissmedic_entries_of(type)
      entries = Hash.new { |h, k| h[k] = [] }
      return entries unless NEWS_CATEGORIES[type]
      LookandfeelBase::DICTIONARIES.each_key do |lang|
        @lang = lang # current_lang
        count = (lang == "de")
        uuid = resolve_category(type, lang)
        offset = 0
        pages = 0
        loop do
          pages += 1
          if pages > NEWS_MAX_PAGES
            LogFile.append("oddb/debug",
              " swissmedic_entries_of #{type} #{lang}: NEWS_MAX_PAGES erreicht, abgebrochen", Time.now.utc)
            break
          end
          url = news_url(uuid, lang, offset)
          answer = JSON.parse(fetch_with_http(url))
          results = answer["results"] || []
          LogFile.append("oddb/debug",
            " swissmedic_entries_of #{type} #{lang}: #{results.size} von #{answer.dig("metadata", "total")} ab #{offset}", Time.now.utc)
          results.each { |result|
            entry = news_entry(result, count)
            next if entries[lang].index { |x| x[:title] == entry[:title] && x[:date] == entry[:date] }
            entries[lang] << entry
          }
          break if results.empty?
          offset += NEWS_PAGE_LIMIT
          break if offset >= answer.dig("metadata", "total").to_i
        end
      end
      entries
    end

    def generate_flavored_rss(name)
      FLAVORED_RSS.each do |flavor|
        l10n_sessions { |stub|
          orig = File.join(RSS_PATH, stub.language, name)
          file = File.basename(name, ".rss") + "-" + flavor + ".rss"
          path = File.join(RSS_PATH, stub.language, file)
          tmp = File.join(RSS_PATH, stub.language, "." + file)
          FileUtils.mkdir_p(File.dirname(path))
          if File.exist?(orig)
            rss = File.read(orig, encoding: "utf-8")
            File.open(tmp, "w:utf-8") do |fh|
              fh.puts rss.gsub("/gcc/", "/#{flavor}/")
            end
            FileUtils.mv(tmp, path)
          end
        }
      end
    end

    def update_swissmedic_feed(type)
      @name = "#{type}.rss"
      @current_issue_count = 0 # only de
      @new_entry_count = 0
      entries = swissmedic_entries_of(type)
      LogFile.append("oddb/debug", " update_swissmedic_feed #{type} name #{@name}: #{entries.size} entries", Time.now.utc)
      if entries.empty?
        # Leer heisst hier nicht "nichts Neues", sondern "nichts gefunden",
        # und das darf nicht still bleiben: der Zweig unten laesst den
        # bestehenden Feed einfach stehen, also waere der Ausfall monatelang
        # unsichtbar. Seit dem Swissmedic-Umbau vom 01.12.2026 laedt die
        # Seite ihre Liste im Browser nach - der alte AEM-Endpunkt
        # (teaserlist.content.paging-N.html) existiert nicht mehr, und ein
        # Abruf vom Server bringt keine Eintraege. Solange das so ist, muss
        # der Lauf es sagen.
        kategorie = NEWS_CATEGORIES[type]
        vorhanden = begin
          news_categories_by_name("de").keys.sort
        rescue
          ["(nicht abfragbar)"]
        end
        raise "#{@name}: 0 Eintraege fuer die Kategorie #{kategorie[:name].inspect} " \
          "(#{kategorie[:uuid]}). Die API kennt derzeit: #{vorhanden.join(", ")}. " \
          "Heisst die Kategorie jetzt anders, gehoert der neue Name in " \
          "NEWS_CATEGORIES; ist sie ganz weg, hat Swissmedic die Rubrik " \
          "entfernt - am 02.12.2026 war genau das der Fall, die Seite " \
          "#{RSS_URLS[:de][type][:human]} antwortete 404."
      end
      unless entries.empty?
        previous_update = @app.rss_updates[@name]
        update_rss_feeds(@name, entries, View::Rss::Swissmedic)
        generate_flavored_rss(@name)
        # re-update (overwrite)
        @app.rss_updates[@name] = if @current_issue_count > 0
          [@@today, @current_issue_count]
        else
          previous_update
        end
        @app.odba_isolated_store
        if @new_entry_count > 0
          @report = {
            "New #{type}.rss feeds" => @new_entry_count,
            "This month(#{@@today.month}) total" => @current_issue_count
          }
        end
      end
      entries
    end

    def update_recall_feed
      update_swissmedic_feed(:recall)
    end

    def update_hpc_feed
      update_swissmedic_feed(:hpc)
    end

    def update_price_feeds(month = @@today)
      @month = month
      cuts = []
      rises = []
      news = []
      cutoff = (month << 1) + 1
      first = Time.local(cutoff.year, cutoff.month, cutoff.day)
      last = Time.local(month.year, month.month, month.day)
      range = first..last
      @app.each_package { |package|
        if (current = package.price_public) \
          && range.cover?(current.valid_from)
          # && (range.include?(current.valid_from)))
          previous = package.price_public(1)
          target = if previous.nil?
            news if current.authority == :sl
          elsif [:sl, :lppv, :bag].include?(package.data_origin(:price_public))
            if previous > current
              cuts
            elsif current > previous
              rises
            end
          end
          target.push(package) if target
        end
      }
      update_rss_feeds("sl_introduction.rss", news, View::Rss::SlIntroduction)
      update_rss_feeds("price_cut.rss", sort_packages(cuts), View::Rss::PriceCut)
      update_rss_feeds("price_rise.rss", sort_packages(rises), View::Rss::PriceRise)
    end
  end
end
