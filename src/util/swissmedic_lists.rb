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
    PACKAGES = /\/zugelassene-packungen-ham_de_fr\./
    PREPARATIONS = /\/erweiterte-arzneimittelliste-ham_de_fr\./
    COMARKETING = /\/co-marketing-nachbasis-ham_de_fr\./
    # Die Meldungen nach Art. 11 VAM (Nicht-Inverkehrbringen und
    # Vertriebsunterbruch), monatlich nachgefuehrt.
    ART11_VAM = /\/liste-meldungen-11-vam_de_fr\./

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
    def self.download_url(pattern, path = HUMAN)
      hrefs = page(path).xpath("//a[@href]").collect { |a| a["href"] }.uniq
      found = hrefs.find { |href| pattern.match(href) }
      unless found
        kandidaten = hrefs.grep(/\.xlsx/).collect { |h| File.basename(h) }
        raise NotFound, "kein Verweis auf #{pattern.inspect} unter #{BASE_URL + path}; " \
          "gefunden wurden: #{kandidaten.join(", ")}"
      end
      found.start_with?("http") ? found : BASE_URL + found
    end
  end
end
