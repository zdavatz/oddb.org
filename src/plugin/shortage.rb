#!/usr/bin/env ruby
require "plugin/plugin"
require "model/package"
require "util/oddbconfig"
require "util/log"
require "util/mail"
require "custom/lookandfeelbase"
require "mechanize"
require "drb"
require "util/latest"
require "util/swissmedic_lists"
require "date"
require "json"
require "simple_xlsx_reader"
require "csv"
require "openssl"
require "securerandom"

module ODDB
  class ShortagePlugin < Plugin
    BASE_URI = "https://www.drugshortage.ch"
    # drugshortage.ch migrated from ASP.NET to WordPress in 2026. The old
    # UebersichtaktuelleLieferengpaesse2.aspx now returns HTTP 500. The new
    # site exposes JSON APIs; api_engpaesse.php is the "show all current
    # shortages" endpoint backing the uebersicht-nach-firmen page. As of
    # June 2026 the endpoint moved under /api/ and status values gained a
    # leading category-number prefix (e.g. "1 aktuell keine Lieferungen").
    SOURCE_URI = BASE_URI + "/api/api_engpaesse.php"
    # June 2026 (later that month): the API began rejecting unsigned requests
    # with HTTP 403 ({"fehler":"Zugriff verweigert – fehlende Header"}). Every
    # call must now carry an HMAC-SHA256 signature over
    # "<timestamp>|<nonce>|<api_name>" together with the X-Timestamp / X-Nonce /
    # X-Signature / X-Requested-With headers. The api name is taken verbatim from
    # the site's inline signing JS (the same scheme backs ds.php and
    # api_engpaesse.php); see #shortage_source_headers. The shared secret is NOT
    # hardcoded — it lives in etc/oddb.yml as drugshortage_hmac_secret (read from
    # the same page source). A browser User-Agent and Referer are sent defensively.
    SHORTAGE_API_NAME = "api_engpaesse"
    SHORTAGE_USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36"
    SHORTAGE_DETAIL_URL = BASE_URI + "/index.php/detail-lieferengpass/?ID="
    # Die Liste der Meldungen nach **Art. 11 VAM** (Arzneimittelverordnung,
    # SR 812.212.21): die Zulassungsinhaberin muss Swissmedic melden, wenn
    # ein Arzneimittel innerhalb eines Jahres nach der Zulassung nicht in
    # Verkehr gebracht wird (Abs. 1) oder wenn der Vertrieb eingestellt oder
    # fuer mehr als ein Jahr unterbrochen wird (Abs. 2-4); nach Abs. 5
    # veroeffentlicht Swissmedic diese Meldungen, monatlich nachgefuehrt.
    # Daraus kommen nomarketing_date, nomarketing_since und
    # nodelivery_since auf dem Package.
    #
    # Die Adresse stand hier bis zum 01.12.2026 festgeschrieben und war mit
    # dem Website-Umbau von Swissmedic tot (404). Sie darf auch nicht wieder
    # festgeschrieben werden: die neue Form /dam/jcr:<uuid>/<name>.<hash>.xlsx
    # traegt einen Inhalts-Hash und wechselt mit jedem Monatsstand.
    # ODDB::SwissmedicLists liest sie von der Uebersichtsseite.

    def initialize app, opts = {reparse: false}
      super(app)
      @@logInfo = []
      @options = opts
      @options ||= {}
      @latest_shortage = File.join(ODDB::WORK_DIR, "json/drugshortage-latest.json")
      @latest_nomarketing = File.join(ODDB::WORK_DIR, "data/xlsx/nomarketing-latest.xlsx")
      @csv_file_path = File.join(ODDB::EXPORT_DIR, "drugshortage.csv")
      @yesterday_csv_file_path = File.join(ODDB::EXPORT_DIR, "drugshortage-#{(@@today - 1).strftime("%Y.%m.%d")}.csv")
      @dated_csv_file_path = File.join(ODDB::EXPORT_DIR, "drugshortage-#{@@today.strftime("%Y.%m.%d")}.csv")
      @report_shortage = []
      @report_nomarketing = []
      LogFile.debug "#{Latest.get_daily_name(@latest_shortage)}"
      FileUtils.rm_f(@latest_shortage) if @options[:reparse] && File.exist?(@latest_shortage)
      FileUtils.rm_f(@latest_nomarketing) if @options[:reparse] && File.exist?(@latest_nomarketing)
    end

    def date
      @@today
    end

    def report
      @report_summary = [sprintf("Update job took %3i seconds", @duration_in_secs.to_i)]
      report_shortage
      report_nomarketing
      return [] unless @has_relevant_changes
      (@report_summary + [""] + @report_nomarketing + [""] + @report_shortage).join("\n")
    end

    def update(agent = Mechanize.new)
      @has_relevant_changes = false
      @agent = agent
      start_time = Time.now
      # Die Lieferengpaesse zuerst, die Art.-11-Liste danach, und ihr Fehler
      # reisst den Lauf nicht mehr ab. Am 01.12.2026 stand update_nomarketing
      # vorne: ein 404 auf der Swissmedic-Liste (Website-Umbau) beendete das
      # ganze Plugin, **bevor** drugshortage.ch ueberhaupt befragt wurde. Der
      # Lieferengpass-Import fiel einen Tag aus, es gab kein
      # drugshortage-<datum>.json und kein CSV - und die Fehlermail hiess
      # "Error: drugshortage.ch", obwohl drugshortage.ch nie im Spiel war.
      # Zwei Quellen, zwei Schicksale.
      update_drugshortage
      nomarketing_error = nil
      begin
        update_nomarketing
      rescue SignalException, Interrupt, SystemExit
        raise
      rescue StandardError => error
        nomarketing_error = error
        LogFile.append("oddb/debug",
          " ShortagePlugin update_nomarketing scheiterte: #{error.class} #{error.message}", Time.now)
      end
      export_drugshortage_csv
      @duration_in_secs = (Time.now.to_i - start_time.to_i)
      # Erst jetzt weiterwerfen: der Export ist durch, die Engpaesse sind
      # drin, und der Fehler kommt trotzdem per Mail - er darf nicht
      # verschluckt werden.
      raise nomarketing_error if nomarketing_error
    end

    def export_drugshortage_csv
      @options = {}
      if report.empty? && File.exist?(@csv_file_path)
        FileUtils.cp(@csv_file_path, @dated_csv_file_path, verbose: true)
        FileUtils.rm_f(@yesterday_csv_file_path) if File.exist?(@yesterday_csv_file_path) && IO.read(@yesterday_csv_file_path).eql?(IO.read(@csv_file_path))
        return
      end

      session = SessionStub.new(@app)
      session.language = "de"
      session.lookandfeel = LookandfeelBase.new(session)
      keys = [:nomarketing_date, :nomarketing_since, :nodelivery_since, :nomarketing_link,
        :shortage_last_update, :shortage_state, :shortage_delivery_date, :shortage_link]
      added_info = ["gtin", "atc", "package_name"]
      sorted = (@found_nomarketings.values + @found_shortages.values).sort_by(&:gtin)
      FileUtils.makedirs(File.dirname(@csv_file_path)) unless File.exist?(File.dirname(@csv_file_path))
      CSV.open(@csv_file_path, "w", col_sep: ";", encoding: "UTF-8") do |csv|
        values = []; (added_info + keys).each do |key|
          next if :gtin.eql?(key)
          values << session.lookandfeel.lookup(key)
        end
        csv << values
        sorted.each do |info|
          values = []
          values << info.gtin
          unless @app.package_by_ean13(info.gtin)
            LogFile.debug "Skipping non existing package #{info.gtin}"
            next
          end
          atc_class = @app.package_by_ean13(info.gtin).atc_class
          values << (atc_class ? atc_class.code : "")
          values << @app.package_by_ean13(info.gtin).name
          keys.each do |key|
            next if :gtin.eql?(key)
            begin
              values << (info[key] ? info[key].to_s.tr(";", ",") : nil)
            rescue => error
              msg = "Got error: #{error} key: #{key} info: #{info}"
              $STDOUT.puts msg
              raise msg
            end
          end
          csv << values
        end
      end
      LogFile.debug "rm #{@yesterday_csv_file_path}"
      FileUtils.rm_f(@yesterday_csv_file_path) if File.exist?(@yesterday_csv_file_path) && IO.read(@yesterday_csv_file_path).eql?(IO.read(@csv_file_path))
      @csv_file_path
    end

    # send a log mail after running the import
    def log_info
      body = report << "\n\n"
      info = super
      parts = []
      if File.exist?(@csv_file_path)
        parts.push ["text/plain", File.basename(@csv_file_path), File.read(@csv_file_path)]
      end
      info.update(parts: parts, report: body)
      info
    end

    private

    def report_shortage
      unless @shortages && @shortages.size > 0
        LogFile.debug "rm #{Latest.get_daily_name(@latest_shortage)}"
        FileUtils.rm_f(Latest.get_daily_name(@latest_shortage))
        @report_summary << "Nothing changed in #{SOURCE_URI}"
        return
      end
      @report_shortage = []
      @report_summary << sprintf("Found           %3i shortages in %s", @found_shortages.size, SOURCE_URI)
      @report_summary << sprintf("Deleted         %3i shortages", @deleted_shortages.size)
      @report_summary << sprintf("Changed         %3i shortages", @changes_shortages.size)
      @report_shortage << "\nDrugShortag changes:"
      @changes_shortages.each { |gtin, changed| @report_shortage << "#{gtin} #{changed.join("\n              ")}" }
      @report_shortage << "\nDrugShortag deletions:"
      @deleted_shortages.each { |gtin| @report_shortage << "#{gtin}" }
      if @deleted_shortages.size > 0 || @changes_shortages.size > 0
        @has_relevant_changes = true
      else
        LogFile.debug "#{Latest.get_daily_name(@latest_shortage)}"
        FileUtils.rm_f(Latest.get_daily_name(@latest_shortage))
      end
    end

    def report_nomarketing
      unless @found_nomarketings && @found_nomarketings.size > 0
        LogFile.debug "#{Latest.get_daily_name(@latest_nomarketing)}"
        FileUtils.rm_f(Latest.get_daily_name(@latest_nomarketing))
        @report_summary << "Nothing changed in #{@nomarketing_href}"
        return
      end
      @report_nomarketing = []
      # Die Adresse als Argument, nie in den Formatstring interpoliert: seit
      # 02.12.2026 heisst die Datei `11%20VAM%20Liste%20Meldungen...`, und
      # sprintf las `%20V` als Formatanweisung ("malformed format string -
      # %V"). Bis zum 01.12.2026 war @nomarketing_href nie gesetzt und die
      # Interpolation deshalb leer - der Fehler schlief, bis die Adresse ein
      # Prozentzeichen bekam.
      @report_summary << sprintf("Found           %3i nomarketings packages for %s", @found_nomarketings.size, @nomarketing_href).strip
      @report_summary << sprintf("Deleted         %3i nomarketings", @deleted_nomarketings.size)
      @report_summary << sprintf("Changed         %3i nomarketings", @changes_nomarketings.size)
      @report_summary << sprintf("Nr. IKSNR       %3i not in oddb.org database", @missing_nomarketings.size)
      @report_nomarketing << "\nNomarketing changes:"
      @changes_nomarketings.each { |gtin, changed| @report_nomarketing << "#{gtin} #{changed.join("\n              ")}" }
      @report_nomarketing << "\nNomarketing deletions:"
      @deleted_nomarketings.each { |gtin| @report_nomarketing << "#{gtin}" }
      @report_nomarketing << "\nIKSNR not found in oddb database:"
      @missing_nomarketings.each { |iksnr| @report_nomarketing << "#{iksnr}" }
      if @deleted_nomarketings.size > 0 || @changes_nomarketings.size > 0
        FileUtils.rm_f(Latest.get_daily_name(@latest_nomarketing), verbose: true)
      else
        @has_relevant_changes = true
      end
    end

    # Build fresh HMAC-signed request headers for the drugshortage.ch API. The
    # server validates an HMAC-SHA256 of "<timestamp>|<nonce>|<api_name>" against
    # the shared secret and rejects stale/replayed requests, so a new timestamp
    # and nonce are generated on every call.
    def shortage_source_headers
      secret = ODDB.config.drugshortage_hmac_secret || ENV["DRUGSHORTAGE_HMAC_SECRET"]
      raise "drugshortage_hmac_secret not set in etc/oddb.yml (or DRUGSHORTAGE_HMAC_SECRET env var). Copy the HMAC_SECRET from the drugshortage.ch page source (uebersicht-nach-firmen)." if secret.to_s.empty?
      timestamp = Time.now.to_i.to_s
      nonce = SecureRandom.hex(8)
      message = "#{timestamp}|#{nonce}|#{SHORTAGE_API_NAME}"
      signature = OpenSSL::HMAC.hexdigest("SHA256", secret, message)
      {
        "User-Agent" => SHORTAGE_USER_AGENT,
        "Referer" => BASE_URI + "/",
        "X-Requested-With" => "XMLHttpRequest",
        "X-Timestamp" => timestamp,
        "X-Nonce" => nonce,
        "X-Signature" => signature
      }
    end

    def update_drugshortage(agent = Mechanize.new)
      @deleted_shortages = []
      @changes_shortages = {}
      @found_shortages = {}
      @shortages = []
      @agent = agent
      latest = Latest.get_latest_file(@latest_shortage, SOURCE_URI, false, shortage_source_headers)
      return unless latest
      puts "\nupdate_drugshortage latest is #{latest}  #{latest && File.exist?(latest)} @latest_shortage #{@latest_shortage} #{File.exist?(@latest_shortage)}"
      content = File.open(@latest_shortage, "r:UTF-8", &:read)
      puts "content is #{content.size} long and #{content.encoding}."
      data = JSON.parse(content)
      records = data["engpaesse"] || []
      gtin_regex = /^\d{13}$/
      @shortages = records.find_all { |r| gtin_regex.match(r["gtin"].to_s) }
      if @shortages.size == 0
        puts(msg = "unable to parse #{SOURCE_URI} via #{@latest_shortage} #{File.size(@latest_shortage)} bytes — found 0 records with gtin in #{records.size} entries")
        raise msg
      end
      @shortages.each do |record|
        added_info = OpenStruct.new
        added_info.gtin = record["gtin"]
        added_info.shortage_last_update = Date.strptime(record["mutation"], "%d.%m.%Y").to_s
        added_info.shortage_state = record["status"].to_s.sub(/\A\d+\s+/, "")
        added_info.shortage_delivery_date = record["lieferdatum"].to_s
        added_info.shortage_link = SHORTAGE_DETAIL_URL + record["id"].to_s
        @found_shortages[added_info.gtin] = added_info
      end
      old_packages_with_shortage = @app.active_packages.find_all do |package|
        package.shortage_link
      end
      # set packages which are no longer in the shortage list to the default values
      old_packages_with_shortage.each do |package|
        next if @found_shortages[package.barcode]
        next unless @app.package_by_ean13(package.barcode)
        @deleted_shortages << "#{package.barcode};#{package.atc_class ? package.atc_class.code : ""};#{package.name}"
        package.no_longer_in_shortage_list
      end
      puts @found_shortages.keys
      @found_shortages.each do |gtin, info|
        pack = @app.package_by_ean13(gtin)
        next unless pack
        pack.no_longer_in_shortage_list if @options[:reparse]
        changed = []
        PackageCommon::Shortage_fields.each do |item|
          in_pack = eval("pack.#{item}")
          in_info = eval("info.#{item}")
          next if in_pack.to_s.eql?(in_info.to_s)
          changed << (msg = "#{item}: #{in_pack} => #{in_info}".rstrip)
        end
        next if changed.size == 0
        @changes_shortages["#{gtin};#{pack.atc_class ? pack.atc_class.code : ""};#{pack.name}"] = changed
        pack.update_shortage_list(info)
      end
    end

    def update_nomarketing
      @deleted_nomarketings = []
      @changes_nomarketings = {}
      @found_nomarketings = {}
      @missing_nomarketings = []
      return unless (path = get_latest_nomarketing_file)
      parse_nomarketing_xlsx(path)
      update_nomarketing_packages
    end

    def get_latest_nomarketing_file
      # @nomarketing_href wurde bis zum 01.12.2026 nirgends zugewiesen,
      # obwohl der Bericht und Package#nomarketing_link es lesen ("Nothing
      # changed in " ohne Adresse). Jetzt steht die Adresse drin, aus der
      # die Liste tatsaechlich kam.
      @nomarketing_href = SwissmedicLists.download_url(SwissmedicLists::ART11_VAM)
      Latest.get_latest_file(@latest_nomarketing, @nomarketing_href)
    end

    def update_nomarketing_packages
      old_packages_with_nomarketing = @app.active_packages.find_all do |package|
        package.nomarketing_date
      end

      # set packages which are no longer in the nomarketing list to the default values
      old_packages_with_nomarketing.each do |package|
        next if @found_nomarketings[package.barcode]
        atc = package.atc_class ? package.atc_class.code : ""
        @deleted_nomarketings << "#{package.barcode};#{atc};#{package.name}"
        package.no_longer_in_nomarketing_list
      end
      @found_nomarketings.each do |gtin, info|
        pack = @app.package_by_ean13(gtin)
        next unless pack
        pack.no_longer_in_nomarketing_list if @options[:reparse]
        changed = []
        PackageCommon::NoMarketing_fields.each do |item|
          in_pack = eval("pack.#{item}")
          in_info = eval("info.#{item}")
          next if in_pack.to_s.eql?(in_info.to_s)
          changed << "#{item}: #{in_pack} => #{in_info}".rstrip
        end
        next if changed.size == 0
        @changes_nomarketings["#{gtin};#{pack.atc_class ? pack.atc_class.code : ""};#{pack.name}"] = changed
        pack.update_nomarketing_list(info)
      end
    end

    def parse_nomarketing_xlsx(path)
      rows = 0
      cols_headers = {0 => /Datum der Meldung/,
                      1 => /Zulassungs-.*nummer.*/m,
                      7 => /Nicht-Inverkehrbringen ab/,
                      8 => /Vertriebsunterbruch ab/}
      first_row = false
      SimpleXlsxReader.open(path).sheets.first.rows.each do |row|
        rows += 1
        unless first_row
          first_row = cols_headers.values.first.match(row[cols_headers.keys.first].to_s)
          if first_row
            cols_headers.each do |cell, expected|
              next if expected.match(row[cell])
              raise "Format of #{path} does not match for cell #{cell} not not match #{expected}. Is #{row[cell]}"
            end
            next
          end
        end
        next unless first_row
        break unless row[0] # empty row
        added_info = OpenStruct.new
        added_info.nomarketing_date = Date.parse(row[cols_headers.keys[0]].to_s) if row[cols_headers.keys[0]] && row[cols_headers.keys[0]]
        added_info.iksnr = row[cols_headers.keys[1]].to_i.to_s
        added_info.nomarketing_since = Date.parse(row[cols_headers.keys[2]].to_s) if row[cols_headers.keys[2]] && row[cols_headers.keys[2]]
        added_info.nodelivery_since = Date.parse(row[cols_headers.keys[3]].to_s) if row[cols_headers.keys[3]] && row[cols_headers.keys[3]]
        added_info.nomarketing_link = @nomarketing_href
        unless @app.registration(added_info.iksnr)
          @missing_nomarketings << added_info.iksnr
          next
        end
        @app.registration(added_info.iksnr).active_packages.each do |package|
          added_info.gtin = package.barcode
          @found_nomarketings[added_info.gtin] = added_info.clone
        end
      end
    end
  end
end
