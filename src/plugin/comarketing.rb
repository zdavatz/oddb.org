#!/usr/bin/env ruby

# ODDB::ComarketingPlugin -- oddb.org -- 29.12.2011 -- mhatakeyama@ywesee.com
# ODDB::ComarketingPlugin -- oddb.org -- 09.05.2006 -- hwyss@ywesee.com

require "plugin/plugin"
require "plugin/swissmedic"
require "util/swissmedic_lists"
require "util/logfile"
require "util/oddbconfig"
require "util/searchterms"
require "drb"
require "simple_xlsx_reader"
require "open-uri"
require "tempfile"
require "cmath"

module ODDB
  class CoMarketingPlugin < Plugin
    # Diese Methode wird aus einer **View** gerufen
    # (View::AdditionalInformation#comarketing setzt damit das href des
    # Co-Marketing-Quadrats auf jeder Packungsseite), und sie holt dafuer
    # eine Seite von swissmedic.ch. Am 01.12.2026 hat sie deshalb zweierlei
    # gerissen: `import_bsv` starb nach fuenfzig Minuten Arbeit beim
    # Rendern der Preis-Feeds mit `OpenURI::HTTPError: 404`, und jede
    # Packungsseite mit Co-Marketing haette Besuchern einen 500 geliefert -
    # die alte Adresse war `BASE_URL + "/swissmedic/de/home/services/listen_neu.html"`,
    # zusammengesetzt und deshalb von einer Suche nach ganzen Adressen nicht
    # zu finden.
    #
    # Zwei Dinge daraus:
    # - Die Adresse kommt jetzt aus `ODDB::SwissmedicLists`, also von der
    #   Uebersichtsseite statt aus einem festgeschriebenen Pfad.
    # - **Sie wirft nie.** Eine View darf nicht an einer Fremdquelle
    #   scheitern; schlaegt das Aufloesen fehl, zeigt der Verweis auf die
    #   Uebersichtsseite, und das Ergebnis wird so oder so gemerkt, damit
    #   nicht jede Anfrage erneut nach draussen greift.
    def self.get_comarketing_url
      @@comarketing_url ||= begin
        SwissmedicLists.download_url(SwissmedicLists::COMARKETING)
      rescue SignalException, Interrupt, SystemExit
        raise
      rescue StandardError => error
        LogFile.append("oddb/debug",
          " CoMarketingPlugin.get_comarketing_url: #{error.class} #{error.message}; " \
          "zeige auf die Uebersichtsseite", Time.now)
        SwissmedicLists::BASE_URL + SwissmedicLists::HUMAN
      end
    end

    def find(iksnr)
      @app.registration(iksnr)
    end

    def _find(name, fuzz = false)
      search_term = ODDB.search_term(name)
      sequences = @app.search_sequences(search_term, fuzz)
      registrations = sequence_registrations(sequences)
      if registrations.size > 1
        if registrations.size > 1 && (match = /,\s*([^,]+)$/u.match(name)) \
           && (galform = @app.galenic_form(match[1]))
          registrations = sequence_registrations(sequences) { |seq|
            galform.equivalent_to?(seq.galenic_form)
          }
          if registrations.size > 1
            registrations = sequence_registrations(sequences) { |seq|
              galform == seq.galenic_form
            }
          end
        end
      end
      if registrations.size == 1
        registrations.first
      end
    end

    def prune_comarketing except_pairs
      table = {}
      except_pairs.each do |original, comarketing|
        table.store comarketing, original
      end
      @app.registrations.each do |iksnr, reg|
        if (com_reg = reg.comarketing_with) && table[iksnr] != com_reg.iksnr
          @app.update reg.pointer, comarketing_with: nil
          @deleted += 1
        end
      end
    end

    def report
      fmt =+ "Found                %3i Co-Marketing-Pairs\n"
      fmt << "of which             %3i were found in the Database\n"
      fmt << "New Connections:     %3i\n"
      fmt << "Deleted Connections: %3i\n\n"
      fmt << "The following        %3i Original/Comarketing-Pairs were not found in the Database:\n"
      txt = sprintf(fmt, @pairs.size, @found, @updated, @deleted, @not_found.size)
      @not_found.each { |original, comarketing|
        txt << sprintf("%s\n -> %s\n\n", original, comarketing)
      }
      txt
    end

    def sequence_registrations(sequences, &block)
      if block
        sequences = sequences.select(&block)
      end
      regs = _sequence_registrations(sequences)
      if regs.size > 1
        regs = _sequence_registrations(sequences.select { |seq| seq.active? })
      end
      regs
    end

    def _sequence_registrations(sequences)
      sequences.collect { |seq|
        seq.registration
      }.uniq.reject { |reg| reg.parallel_import }
    end

    def get_pairs(url)
      tempfile = Tempfile.new("comarketing.xlsx")
      save_file(tempfile.path, fetch_with_http(url))
      pairs = []
      rows = SimpleXlsxReader.open(tempfile.path).sheets.first.rows
      rows.each do |row|
        if row[0] and row[0].to_i > 0
          original_iksnr = "%05d" % row[0].to_i.to_s
          comarket_iksnr = "%05d" % row[3].to_i.to_s
          pairs << [original_iksnr, comarket_iksnr]
        end
      end
      tempfile.close
      pairs.uniq
    end

    def update
      @deleted = 0
      @updated = 0
      @found = 0
      @not_found = []
      @pairs = get_pairs(CoMarketingPlugin.get_comarketing_url)
      @pairs.each { |pair|
        update_pair(*pair)
      }
      prune_comarketing @pairs
    end

    def update_pair(original_iksnr, comarketing_iksnr)
      if (original = find(original_iksnr)) \
         && (comarketing = find(comarketing_iksnr))
        @found += 1
        update_registration(original, comarketing)
      else
        @not_found.push([original_iksnr, comarketing_iksnr])
      end
    end

    def update_registration(original, comarketing)
      unless (old = comarketing.comarketing_with) \
             && old.pointer == original.pointer
        @updated += 1
        @app.update(comarketing.pointer,
          {comarketing_with: original.pointer}, :swissmedic)
      end
    end
  end
end
