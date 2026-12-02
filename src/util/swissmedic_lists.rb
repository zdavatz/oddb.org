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

    def self.download_url(pattern, path = HUMAN)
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
