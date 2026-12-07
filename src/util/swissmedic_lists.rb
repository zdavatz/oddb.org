#!/usr/bin/env ruby

# ODDB::SwissmedicLists -- oddb.org -- 01.12.2026
#
# Swissmedic hat seine Website am 01.12.2026 umgebaut (die Ankuendigung steht
# unter /de/news-reference/news/new-swissmedic-website.html). Dabei ist der
# ganze alte Pfadbaum verschwunden:
#
#   /swissmedic/de/home/services/listen_neu.html                  -> 404
#   /dam/swissmedic/de/dokumente/internetlisten/<name>.xlsx...    -> 404
#
# Die Uebersicht heisst jetzt
# /de/therapeutic-products-lists-data/listen-und-verzeichnisse/..., und die
# Dateien liegen unter
#
#   /dam/jcr:<uuid>/<dateiname>_de_fr.<hash>.xlsx
#
# Daran haengt der eigentliche Punkt dieses Moduls: **der Hash ist ein
# Fingerabdruck des Inhalts und die UUID die Knoten-ID im CMS**. Beide
# wechseln, sobald Swissmedic eine neue Fassung hochlaedt - eine
# festgeschriebene Adresse ist also schon beim naechsten Monatsstand tot.
# Genau so ist die Art.-11-Liste in `ShortagePlugin` gestorben, nur dass die
# dort von Anfang an festgeschrieben war. Deshalb: immer die
# Uebersichtsseite lesen und den Verweis dort suchen.
#
# Gesucht wird ueber den **Dateinamen im href**, nicht ueber den Linktext.
# Der alte Code nahm den Text (`/Zugelassene Packungen/`), und den gibt es
# auf der neuen Seite nicht mehr: die Verweise heissen jetzt nach der Datei
# ("zugelassene-packungen-ham_de_fr XLSX 3 MB"). Der Dateiname ist das
# stabilste, was die Seite hergibt.
#
# Nicht gefunden heisst **Ausnahme**, nicht nil. Ein stilles nil hat am
# 01.12.2026 drei Jobs mit 404 sterben lassen, waehrend der Cron-Wrapper
# "All updates completed successfully (exit 0)" schrieb.
#
# Das einzige hier Festgeschriebene ist der Pfad der Uebersichtsseite. Das
# ist ein Pfad, keine Pruefsumme, aber Swissmedic hat die Umstellung
# "schrittweise im Verlauf des Dienstags" gefahren und die
# Kurzlink-Umleitungen "im Laufe des Tages" gesetzt - diese Pfade sind am
# Vormittag des 01.12.2026 gemessen, also mitten in der Umstellung, und
# gehoeren nachgeprueft.

require "open-uri"
require "net/http"
require "nokogiri"
require "util/logfile"

module ODDB
  module SwissmedicLists
    BASE_URL = "https://www.swissmedic.ch"

    # Die Uebersichtsseiten, auf denen die xlsx-Listen verlinkt sind.
    HUMAN = "/de/therapeutic-products-lists-data/listen-und-verzeichnisse/verzeichnisse-humanarzneimittel.html"
    VETERINARY = "/de/therapeutic-products-lists-data/listen-und-verzeichnisse/verzeichnisse-tierarzneimittel.html"

    # Die Dateinamen, auf die wir pruefen. Jeweils bis zum Hash verankert,
    # damit `erweiterte-arzneimittelliste-ham_de_fr` nicht auch die
    # datierte Fassung `erweiterte-arzneimittelliste-ham-oind-29022024_de_fr`
    # trifft - die steht auf derselben Seite.
    #
    # **Die Muster pruefen Woerter, keine Schreibweise.** Am 01.12.2026
    # hiessen die Dateien `zugelassene-packungen-ham_de_fr.<hash>.xlsx`, am
    # Nachmittag des 02.12.2026 `Zugelassene_Packungen%20HAM_30112026.<hash>.xlsx`
    # - alle vier auf einmal, und der Lieferengpass-Lauf um 15:52 starb mit
    # NotFound. Die Knoten-IDs (`/dam/jcr:<uuid>`) blieben dabei gleich;
    # umbenannt wurde nur der Dateiname. Deshalb vergleicht `normalize` den
    # Namen URL-dekodiert, klein und mit `-`, `_`, `%20` und Leerzeichen als
    # einem Trenner, und die Muster unten stehen gegen diese Form - beide
    # Schreibweisen treffen, und ein Datum im Namen stoert nicht.
    #
    # Vorsicht bei den Nachbarn auf derselben Seite: `zugelassene
    # arzneimittel ham` ist nicht die Packungsliste, und neben `erweiterte
    # arzneimittelliste ham ind` steht `... ham oind` (ohne Indikation).
    PACKAGES = /\Azugelassene packungen ham\b/
    PREPARATIONS = /\Aerweiterte arzneimittelliste ham\b(?!.*\boind\b)/
    COMARKETING = /\Aco marketing nachbasis ham\b/
    # Die Meldungen nach Art. 11 VAM (Nicht-Inverkehrbringen und
    # Vertriebsunterbruch), monatlich nachgefuehrt. Einmal "liste meldungen
    # 11 vam", einmal "11 vam liste meldungen" - die Reihenfolge wechselte.
    ART11_VAM = /\b11 vam\b.*\bmeldungen\b|\bmeldungen\b.*\b11 vam\b/

    # **Die stabilen Adressen, von Swissmedic zugesagt.** Am 07.12.2026
    # schrieb Stefania Camerata (Fall 79930): "Die jcr:<UUID> sollte auch
    # Bestand haben, wenn ein Webredaktor im Asset Manager den Ordnerpfad
    # oder den Dateinamen aendert." Das deckt sich mit der Beobachtung vom
    # 03.12.2026, als alle vier Dateien umbenannt wurden und die Knoten-IDs
    # blieben. Deshalb geht `download_url` zuerst hierhin und sucht die
    # Uebersichtsseite nur noch als Rueckfall ab.
    #
    # Swissmedic nannte daneben Pfad-Adressen
    # (`/dam/swissmedic/de/dokumente/internetlisten/zugelassene_packungen_ham.xlsx`),
    # die dieselben Bytes liefern. Genommen wird die Knoten-Adresse, weil
    # genau sie zugesagt ist; ein Pfad haengt am Ordner und am Namen.
    #
    # ART11_VAM nannte die Mail nicht. Der Knoten ist seit dem 01.12.2026
    # derselbe geblieben, auch ueber die Umbenennung vom 02.12.2026; die
    # Nachfrage dazu laeuft (Entwurf vom 08.12.2026 an Fall 79930).
    STABLE = {
      PACKAGES => "#{BASE_URL}/dam/jcr:4ae7cc38-8e86-46e8-9b6f-fd43f9b29f50",
      PREPARATIONS => "#{BASE_URL}/dam/jcr:8a79b49d-be31-4638-86af-939d4d135ba0",
      COMARKETING => "#{BASE_URL}/dam/jcr:6ce9af31-251c-42cd-8f42-e70882e58db4",
      ART11_VAM => "#{BASE_URL}/dam/jcr:d3075d52-a130-42a8-bd8f-e4f7c6e25bc3"
    }.freeze

    class NotFound < RuntimeError; end

    def self.log(msg)
      LogFile.append("oddb/debug", " SwissmedicLists #{msg}", Time.now)
    end

    # Die Seite nur einmal je Prozess holen: swissmedic.rb braucht drei
    # Verweise davon, shortage.rb einen.
    def self.page(path = HUMAN)
      @pages ||= {}
      @pages[path] ||= begin
        html = URI.open(BASE_URL + path).read
        log "fetched #{path} (#{html.size} bytes)"
        Nokogiri::HTML(html)
      end
    end

    def self.forget
      @pages = nil
      @available = nil
    end

    # Antwortet die Adresse mit einer Tabelle? Ein HEAD genuegt: am
    # 08.12.2026 gab ein gueltiger Knoten `200` mit
    # `application/vnd.openxmlformats-officedocument.spreadsheetml.sheet`,
    # ein unbekannter `404` mit `text/html`, beides ohne Weiterleitung. Das
    # Ergebnis gilt fuer den ganzen Prozess. Ein Netzfehler heisst "nicht
    # verfuegbar" und fuehrt zum Rueckfall, nicht zum Abbruch.
    def self.available?(url)
      @available ||= {}
      return @available[url] if @available.key?(url)
      @available[url] = begin
        uri = URI(url)
        antwort = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
          open_timeout: 20, read_timeout: 30) { |http| http.head(uri.request_uri) }
        antwort.is_a?(Net::HTTPSuccess) && antwort["content-type"].to_s.include?("spreadsheetml")
      rescue StandardError => error
        log "available? #{url}: #{error.class} #{error.message}"
        false
      end
    end

    # Die absolute Adresse des Downloads, dessen href auf `pattern` passt.
    # Der Dateiname eines Verweises in der Form, gegen die die Muster
    # stehen: `Zugelassene_Packungen%20HAM_30112026.08a7....xlsx` wird zu
    # `zugelassene packungen ham 30112026.08a7....xlsx`.
    def self.normalize(href)
      name = File.basename(href.to_s.split("?").first.to_s)
      name = begin
        URI.decode_www_form_component(name)
      rescue ArgumentError
        name
      end
      name.downcase.gsub(/[-_\s]+/, " ")
    end

    # Die Adresse der Liste: die stabile, wenn sie antwortet, sonst die,
    # die auf der Uebersichtsseite unter dem passenden Dateinamen steht.
    def self.download_url(pattern, path = HUMAN)
      if (stable = STABLE[pattern])
        return stable if available?(stable)
        log "stabile Adresse #{stable} antwortet nicht mit einer Tabelle - suche auf #{path}"
      end
      hrefs = page(path).xpath("//a[@href]").collect { |a| a["href"] }.uniq
      found = hrefs.find { |href| href.include?(".xlsx") && pattern.match(normalize(href)) }
      unless found
        kandidaten = hrefs.grep(/\.xlsx/).collect { |h| File.basename(h) }
        raise NotFound, "kein Verweis auf #{pattern.inspect} unter #{BASE_URL + path}; " \
          "gefunden wurden: #{kandidaten.join(", ")}"
      end
      found.start_with?("http") ? found : BASE_URL + found
    end
  end
end
