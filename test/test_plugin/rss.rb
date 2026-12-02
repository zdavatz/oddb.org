#!/usr/bin/env ruby

# ODDB::TestRssPlugin -- oddb.org -- 21.11.2012 -- yasaka@ywesee.com
# ODDB::TestRssPlugin -- oddb.org -- 29.06.2011 -- mhatakeyama@ywesee.com

require "date"
require "pathname"

require "minitest/autorun"
require "flexmock/minitest"
require "stringio"

root = Pathname.new(__FILE__).realpath.parent.parent.parent
$: << root.join("test").join("test_plugin")
$: << root.join("src")

require "plugin"
require "plugin/rss"

module ODDB
  class RssPlugin < Plugin
    RSS_PATH = File.join(ODDB::TEST_DATA_DIR, "rss")
  end

  class TestRssPlugin < Minitest::Test
    Section = "00135"
    def setup
      @current = flexmock("current", valid_from: Time.local(2011, 2, 3))
      @package = flexmock("package",
        price_public: @current,
        data_origin: "data_origin")
      @app = FlexMock.new "app"
      @plugin = flexmock("rss_plugin", RssPlugin.new(@app))
    end

    FLAVORS_UNDER_TEST = %w[just-medical test-flavor]

    def teardown
      path = RssPlugin::RSS_PATH
      %w[recall hpc].each do |feed|
        %w[de fr en].each do |lang|
          FLAVORS_UNDER_TEST.each do |flavor|
            file = File.join(path, lang, "#{feed}-#{flavor}.rss")
            if File.exist?(file)
              File.unlink(file)
            end
          end
        end
      end
      super # to clean up FlexMock
    end

    def test_report
      @plugin.instance_eval("@report = {'New recall.rss feeds' => 2, 'This month(2) total' => 2}", __FILE__, __LINE__)
      expected = <<~REPORT
        New recall.rss feeds:              2
        This month(2) total:               2
      REPORT
      assert_equal(expected.chomp, @plugin.report)
    end

    def test_sort_packages
      assert_equal([@package], @plugin.sort_packages([@package]))
    end

    def test_swissmedic_entries_of__with_unknown_type
      assert_empty(@plugin.swissmedic_entries_of(:invalid_type))
    end

    # FLAVORED_RSS is empty since the just-medical flavor was retired, so no
    # flavored copies are written any more.
    def test_generate_flavored_rss__writes_nothing_when_no_flavors
      assert_equal([], @plugin.generate_flavored_rss("recall.rss"))
      %w[de fr en].each do |lang|
        refute(File.exist?(File.join(RssPlugin::RSS_PATH, lang, "recall-just-medical.rss")))
      end
    end

    # The mechanism itself must keep working, so a flavor can be added back.
    def test_generate_flavored_rss__copies_and_rewrites_links_for_a_flavor
      stub_const_flavors(["test-flavor"]) do
        assert_equal(["test-flavor"], @plugin.generate_flavored_rss("recall.rss"))
        %w[de fr en].each do |lang|
          path = File.join(RssPlugin::RSS_PATH, lang, "recall-test-flavor.rss")
          assert(File.exist?(path), "must write #{path}")
          refute_match("/gcc/", File.read(path), "/gcc/ links must be rewritten")
        end
      end
    end

    def test_generate_flavored_rss__with_hpc
      stub_const_flavors(["test-flavor"]) do
        assert_equal(["test-flavor"], @plugin.generate_flavored_rss("hpc.rss"))
        %w[de fr en].each do |lang|
          assert(File.exist?(File.join(RssPlugin::RSS_PATH, lang, "hpc-test-flavor.rss")))
        end
      end
    end

    def stub_const_flavors(flavors)
      previous = RssPlugin::FLAVORED_RSS
      RssPlugin.send(:remove_const, :FLAVORED_RSS)
      RssPlugin.const_set(:FLAVORED_RSS, flavors)
      yield
    ensure
      RssPlugin.send(:remove_const, :FLAVORED_RSS)
      RssPlugin.const_set(:FLAVORED_RSS, previous)
    end

    def test_update_swissmedic_feed__with_recall
      flexmock(@app) do |app|
        app.should_receive(:rss_updates).and_return({})
        app.should_receive(:odba_isolated_store).times(1)
      end
      flexmock(@plugin) do |plug|
        plug.should_receive(:update_rss_feeds)
        plug.should_receive(:swissmedic_entries_of).with(:recall).and_return(["entry"])
      end
      assert_equal(["entry"], @plugin.update_swissmedic_feed(:recall))
    end

    def test_update_swissmedic_feed__with_hpc
      flexmock(@app) do |app|
        app.should_receive(:rss_updates).and_return({})
        app.should_receive(:odba_isolated_store).times(1)
      end
      flexmock(@plugin) do |plug|
        plug.should_receive(:update_rss_feeds)
        plug.should_receive(:swissmedic_entries_of).with(:hpc).and_return(["entry"])
      end
      assert_equal(["entry"], @plugin.update_swissmedic_feed(:hpc))
    end

    def test_update_recall_feed
      flexmock(@plugin) do |plug|
        plug.should_receive(:update_swissmedic_feed).with(:recall).and_return(nil)
      end
      assert_nil(@plugin.update_recall_feed)
    end

    def test_update_hpc_feed
      flexmock(@plugin) do |plug|
        plug.should_receive(:update_swissmedic_feed).with(:hpc).and_return(nil)
      end
      assert_nil(@plugin.update_hpc_feed)
    end

    def test_update_price_feeds
      flexmock(@app).should_receive(:each_package).and_yield(@package)
      assert_nil(@plugin.update_price_feeds(Date.new(2011, 2, 3)))
    end

    def test_update_price_feeds__previous_nil
      flexmock(@package) do |p|
        p.should_receive(:price_public).with_no_args.and_return(@current)
        # p.should_receive(:price_public).with(1).once.and_return(nil)
      end
      flexmock(@current, authority: :sl)
      flexmock(@app).should_receive(:each_package).and_yield(@package)
      flexmock(@plugin, update_rss_feeds: "update_rss_feeds")
      assert_equal("update_rss_feeds", @plugin.update_price_feeds(Date.new(2011, 2, 3)))
    end

    def test_update_price_feeds__sl
      flexmock(@app).should_receive(:each_package).and_yield(@package)
      flexmock(@package, data_origin: :sl)
      flexmock(@current, :> => true)
      flexmock(@plugin, update_rss_feeds: "update_rss_feeds")
      assert_equal("update_rss_feeds", @plugin.update_price_feeds(Date.new(2011, 2, 3)))
    end

    def test_update_price_feeds__sl__current
      flexmock(@app).should_receive(:each_package).and_yield(@package)
      flexmock(@package, data_origin: :sl)
      previous = flexmock("previous")
      flexmock(@package) do |p|
        p.should_receive(:price_public).with_no_args.and_return(@current)
        #        p.should_receive(:price_public).with(1).once.and_return(previous)
      end
      flexmock(previous, :> => false)
      flexmock(@current, :> => true)
      flexmock(@plugin, update_rss_feeds: "update_rss_feeds")
      assert_equal("update_rss_feeds", @plugin.update_price_feeds(Date.new(2011, 2, 3)))
    end

    # Die Eintraege kommen seit dem Swissmedic-Umbau vom 01.12.2026 aus der
    # Nachrichten-API (/.rest/news/v1), nicht mehr aus dem HTML der
    # Uebersichtsseite - dort steht die Liste nicht mehr. Die Fixtures sind
    # echte Antworten vom 01.12.2026, auf drei Treffer gekuerzt und mit
    # metadata.total = 3, damit die Blaetterschleife nach einem Abruf endet.
    #
    # compose_oddb_link holt zusaetzlich die Detailseite und sucht die
    # Zulassungsnummer in deren Tabelle; dafuer bleiben die beiden alten
    # Detailseiten-Fixtures, die das weiter abbilden.
    def setup_news_api
      @app.should_receive(:rss_updates).and_return({})
      @app.should_receive(:odba_isolated_store).and_return("odba_isolated_store")
      example_dir = File.join(ODDB::TEST_DATA_DIR, "html/swissmedic")
      json_dir = File.join(ODDB::TEST_DATA_DIR, "json")
      @news = {}
      [:hpc, :recall].each { |type|
        datei = File.join(json_dir, "news-#{type}.json")
        assert(File.exist?(datei), "Fixture fehlt: #{datei}")
        @news[type] = JSON.parse(File.read(datei))
        uuid = ODDB::RssPlugin::NEWS_CATEGORIES[type][:uuid]
        ODDB::RssPlugin::RSS_URLS.each_key { |lang|
          # Zwei Abrufe je Sprache: resolve_category fragt mit `limit=1`, ob
          # die UUID ueberhaupt noch etwas hergibt (seit 02.12.2026, als
          # Swissmedic die HPC-Kategorie entfernt hat), dann holt
          # swissmedic_entries_of die Seite.
          [1, ODDB::RssPlugin::NEWS_PAGE_LIMIT].each { |limit|
            url = @plugin.send(:news_url, uuid, lang.to_s, 0, limit)
            @plugin.should_receive(:fetch_with_http).with(url).and_return(File.read(datei))
          }
        }
      }
      # Jede Detailseite, die news_entry anfaesst, auf eine Fixture legen -
      # eine echte Zulassungsnummer in einer echten Tabelle.
      detail = File.read(File.join(example_dir, "dhpc-dantrolen-ivinjektionsloesung.html"))
      @plugin.should_receive(:fetch_with_http).and_return(detail)
    end

    def test_news_entry_maps_the_api_fields
      setup_news_api
      result = @news[:hpc]["results"].first
      entry = @plugin.send(:news_entry, result)
      assert_equal("DHPC – Respreeza (alpha-1-proteinasi inhibitor humanum)", entry[:title])
      assert_equal("https://www.swissmedic.ch" + result["link"], entry[:link])
      # ISO rein, %d.%m.%Y raus - so stand es auch vor dem Quellenwechsel im
      # Feed, damit die Leser nichts merken.
      assert_equal("04.11.2026", entry[:date])
      assert_match(/Defekte der Verschlussintegrit/, entry[:description])
    end

    # Die Beschreibung bleibt "<Verweis auf oddb><br><Untertitel>".
    def test_news_entry_keeps_the_oddb_registration_link
      setup_news_api
      entry = @plugin.send(:news_entry, @news[:hpc]["results"].first)
      assert_match(%r{<a href='[^']*/de/gcc/show/reg/45217'[^>]*>}, entry[:description],
        "der Verweis auf die Registrierung kommt aus der Detailseite")
      assert_match(/<br>/, entry[:description])
    end

    def test_swissmedic_entries_of__with_hpc
      setup_news_api
      entries = @plugin.update_hpc_feed
      assert_equal(["de", "fr", "en"], entries.keys)
      assert_equal(3, entries["de"].length)
      assert_equal("DHPC – Respreeza (alpha-1-proteinasi inhibitor humanum)", entries["de"].first[:title])
      assert_equal("04.11.2026", entries["de"].first[:date])
    end

    def test_swissmedic_entries_of__with_recall
      setup_news_api
      entries = @plugin.update_recall_feed
      assert_equal(["de", "fr", "en"], entries.keys)
      assert_equal(3, entries["de"].length)
      assert_equal("Chargenrückruf – Tavneos, Hartkapseln", entries["de"].first[:title])
      assert_equal("30.11.2026", entries["de"].first[:date])
    end

    # Ein unbekannter Typ hat keine Kategorie und darf nichts abrufen.
    def test_swissmedic_entries_of__without_a_category
      @plugin.should_receive(:fetch_with_http).never
      assert_empty(@plugin.send(:swissmedic_entries_of, :gibt_es_nicht))
    end

    # Am 02.12.2026 gab die HPC-UUID 0 Eintraege, weil Swissmedic die
    # Kategorie entfernt hatte. Legt Swissmedic sie unter neuer UUID wieder
    # an, soll der Lauf sie am **Namen** finden, ohne Codeaenderung.
    def test_resolve_category_finds_a_new_uuid_by_name
      alt = ODDB::RssPlugin::NEWS_CATEGORIES[:hpc][:uuid]
      neu = "99999999-aaaa-bbbb-cccc-dddddddddddd"
      leer = {"results" => [], "metadata" => {"total" => 0}}.to_json
      katalog = {"results" => [{"categories" => [{"name" => "DHPC/HPC", "uuid" => neu}]}],
                 "metadata" => {"total" => 1}}.to_json
      @plugin.should_receive(:fetch_with_http)
        .with(@plugin.send(:news_url, alt, "de", 0, 1)).and_return(leer)
      @plugin.should_receive(:fetch_with_http)
        .with(@plugin.send(:news_url, nil, "de", 0)).and_return(katalog)
      assert_equal(neu, @plugin.send(:resolve_category, :hpc, "de"))
    end

    # Gibt es auch den Namen nicht, bleibt es bei der bekannten UUID - und
    # das Ergebnis ist leer, worauf update_swissmedic_feed wirft.
    def test_resolve_category_keeps_the_known_uuid_when_the_name_is_gone
      alt = ODDB::RssPlugin::NEWS_CATEGORIES[:hpc][:uuid]
      leer = {"results" => [], "metadata" => {"total" => 0}}.to_json
      ohne = {"results" => [{"categories" => [{"name" => "Chargenrückrufe", "uuid" => "x"}]}],
              "metadata" => {"total" => 1}}.to_json
      @plugin.should_receive(:fetch_with_http)
        .with(@plugin.send(:news_url, alt, "de", 0, 1)).and_return(leer)
      @plugin.should_receive(:fetch_with_http)
        .with(@plugin.send(:news_url, nil, "de", 0)).and_return(ohne)
      assert_equal(alt, @plugin.send(:resolve_category, :hpc, "de"))
    end

    # Hier stand ein `while true`, dessen Abbruch an einem Text auf der
    # Seite hing. Jetzt begrenzt NEWS_MAX_PAGES die Zahl der Abrufe - ohne
    # das holte eine Quelle, die immer dasselbe liefert, ewig weiter.
    def test_paging_stops_at_news_max_pages
      @app.should_receive(:rss_updates).and_return({})
      @app.should_receive(:odba_isolated_store).and_return("odba_isolated_store")
      # Eine Antwort, die nie zu Ende geht: total viel groesser als alles,
      # was die Seiten liefern.
      endlos = {"results" => [{"title" => "x", "subline" => "", "link" => "/de/x.html",
                               "lastModificationDate" => "2026-11-04"}],
                "metadata" => {"total" => 10_000_000}}.to_json
      @plugin.should_receive(:fetch_with_http).and_return(endlos)
      entries = @plugin.send(:swissmedic_entries_of, :hpc)
      # Drei Sprachen, je hoechstens NEWS_MAX_PAGES Abrufe - und weil alle
      # Seiten denselben Eintrag liefern, bleibt je Sprache einer uebrig.
      assert_equal(1, entries["de"].length)
    end
  end
end
