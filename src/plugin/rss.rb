#!/usr/bin/env ruby

# RssPlugin -- oddb.org -- 18.03.2013 -- yasaka@ywesee.com
# RssPlugin -- oddb.org -- 16.08.2007 -- hwyss@ywesee.com

require "date"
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
    # Swissmedic hat seine Website am 01.12.2026 umgebaut. Der alte Baum
    # /swissmedic/<lang>/home/... ist vollstaendig weg (404), und die neuen
    # Pfade sind in allen vier Sprachen gleich - nur das Sprachkuerzel
    # wechselt, waehrend vorher jede Sprache ihren eigenen Pfad hatte.
    RSS_PATHS = {
      hpc: "/product-safety/medicines-safety-information/Sicherheitskommunikation---HPC.html",
      recall: "/product-safety/medicines-market-surveillance/batch-recalls-human-medicines.html"
    }
    RSS_URLS = LookandfeelBase::DICTIONARIES.keys.each_with_object({}) { |lang, alle|
      alle[lang.to_sym] = RSS_PATHS.each_with_object({}) { |(type, path), je_typ|
        url = "https://www.swissmedic.ch/#{lang}#{path}"
        # :index war bis zum Umbau eine eigene Adresse: die AEM-Teaserliste
        # (.../_jcr_content/par/teaserlist.content.paging-N.html), die die
        # Eintraege als HTML-Schnipsel lieferte und ueber die paging-Nummer
        # weiterblaetterte. Das neue CMS (Magnolia) hat sie nicht; die Liste
        # wird im Browser nachgeladen. Bis eine neue Quelle da ist zeigt
        # :index deshalb auf die Seite selbst - swissmedic_entries_of laedt
        # sie, findet keine Eintraege und sagt es (siehe
        # update_swissmedic_feed), statt den Feed still einfrieren zu lassen.
        je_typ[type] = {human: url, index: url}
      }
    }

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

    def detail_info(host, container, count = false)
      entry = {}
      entry[:link] = host + container.xpath(".//h3/a").first.attributes["href"].text
      oddb_link = compose_oddb_link(entry[:link])
      @downloaded_urls[entry[:link]] = true
      @current_issue_count ||= 0 # for unit test
      @new_entry_count ||= 0
      title = container.xpath(".//h3/a").text
      entry[:title] = title
      date_field = container.xpath(".//div/p[@class='teaserDate']").text
      entry[:date] = date_field
      entry[:description] = oddb_link + "<br>" + container.xpath(".//div/p")[1..-1].text
      date = Date.parse(date_field.to_s)
      if count
        if date.year == @@today.year and date.month == @@today.month
          # LogFile.append('oddb/debug', " rss adding current issue: #{date.to_s} #{title}", Time.now.utc)
          @current_issue_count += 1
        end
        if @app.rss_updates[@name] and date >= @app.rss_updates[@name].first
          @new_entry_count += 1
          LogFile.append("oddb/debug", " rss adding new entry: #{date} #{title}", Time.now.utc)
        end
      end
      entry
    end

    def swissmedic_entries_of(type)
      entries = Hash.new { |h, k| h[k] = [] }
      return entries unless RSS_URLS[LookandfeelBase::DICTIONARIES.keys.first.to_sym].keys.index(type)
      LookandfeelBase::DICTIONARIES.each_key do |lang|
        @lang = lang # current_lang
        count = (lang == "de")
        base_uri = RSS_URLS[lang.to_sym][type][:index]
        uri = URI(base_uri)
        host = uri.scheme + "://" + uri.host
        # **Kein Weiterblaettern mehr.** Hier stand eine Endlosschleife, die
        # die naechste Seite mit `base_uri.gsub("1", step_nr.to_s)` baute -
        # die AEM-Teaserliste hiess `...paging-1.html?pageIndex=1`, und die
        # beiden Einsen wurden durch die Seitenzahl ersetzt. Abbruch war der
        # Text "Keine Resultate" bzw. seit Januar 2019 "Keine Ergebnisse";
        # als Swissmedic ihn damals umbenannte, lief der Import nicht fertig.
        #
        # Seit dem Website-Umbau vom 01.12.2026 gibt es diesen Endpunkt
        # nicht mehr, und die neuen Adressen enthalten **keine "1"**: `gsub`
        # waere wirkungslos, die Schleife holte ewig dieselbe Seite, und das
        # Abbruchwort kaeme nie. Deshalb genau ein Abruf je Sprache. Wenn
        # eine neue Quelle da ist, kommt das Blaettern mit ihr zurueck - und
        # dann nicht wieder ueber `gsub` auf der ganzen Adresse.
        page = Nokogiri::HTML(fetch_with_http(base_uri))
        page.xpath(".//div[@class='row']").each do |item|
          result = detail_info(host, item, count)
          entries[lang] << result if result and !entries[lang].index { |x| x[:title] == result[:title] and x[:date] == result[:date] }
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
        raise "#{@name}: #{RSS_URLS[LookandfeelBase::DICTIONARIES.keys.first.to_sym][type][:index]} " \
          "geladen, aber 0 Eintraege gefunden. Swissmedic rendert die Liste seit dem " \
          "Website-Umbau vom 01.12.2026 clientseitig; dieser Feed braucht eine neue Quelle."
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
