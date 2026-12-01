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

    def setup_marktueberwachung
      @host = "https://www.swissmedic.ch"
      @first_recall = {link: "https://www.swissmedic.ch/swissmedic/de/home/humanarzneimittel/marktueberwachung/qualitaetsmaengel-und-chargenrueckrufe/chargenrueckrufe/chargenrueckruf-acnecremepluswidmer.html",
                       title: "Chargenrückruf – Acne Crème plus Widmer",
                       date: "07.11.2017",
                       description: "<a href='https://ch.oddb.org/de/gcc/show/reg/47033' target='_blank'>Swissmedic-Registration 47033</a><br>Die Firma Louis Widmer AG zieht vorsorglich die obenerwähnten Chargen von 47033 Acne Crème plus Widmer bis auf Stufe Detailhandel vom Markt zurück. "}
      @first_hpc = {link: "https://www.swissmedic.ch/swissmedic/de/home/humanarzneimittel/marktueberwachung/health-professional-communication--hpc-/dhpc-dantrolen-ivinjektionsloesung.html",
                    title: "DHPC - Dantrolen i.v., Injektionslösung",
                    date: "17.11.2017",
                    description: "<a href='https://ch.oddb.org/de/gcc/show/reg/45217' target='_blank'>Swissmedic-Registration 45217</a><br>Die Firma Norgine AG informiert über wichtige, die Anwendung von Dantrolen i.v., Injektionslösung betreffende Änderungen."}

      @app.should_receive(:rss_updates).and_return({})
      @app.should_receive(:odba_isolated_store).and_return("odba_isolated_store")
      example_dir = File.join(ODDB::TEST_DATA_DIR, "html/swissmedic")
      @hpc_example_url = "https://www.swissmedic.ch/swissmedic/de/home/humanarzneimittel/marktueberwachung/health-professional-communication--hpc-/dhpc-dantrolen-ivinjektionsloesung.html"
      @recall_example_url = "https://www.swissmedic.ch/swissmedic/de/home/humanarzneimittel/marktueberwachung/health-professional-communication--hpc-/dhpc-dantrolen-ivinjektionsloesung.html"
      # Bis zum 01.12.2026 wurden hier drei Seiten je Sprache und Typ
      # nachgestellt: die Adresse der AEM-Teaserliste trug die Seitenzahl
      # (`paging-1.html?pageIndex=1`), der Test ersetzte die "1" wie der
      # Code selbst, und Seite 3 war `page-empty.html` als Abbruch. Mit dem
      # Swissmedic-Umbau ist dieser Endpunkt weg, `swissmedic_entries_of`
      # holt genau eine Seite je Sprache, und die neuen Adressen enthalten
      # keine "1" - die drei Durchgaenge haetten dieselbe Adresse dreimal
      # gestubt, mit der leeren Seite als letztem Gewinner.
      #
      # Die Fixtures bleiben: sie sind der Abzug der alten Teaserliste und
      # pruefen weiter, dass `detail_info` und die Zeilen-Erkennung
      # funktionieren. Was sie **nicht** mehr pruefen, ist das Blaettern -
      # das gibt es nicht mehr zu pruefen.
      ODDB::RssPlugin::RSS_URLS.each do |lang, lang_cont|
        [:hpc, :recall].each do |rss_type|
          url = ((rss_type == :hpc) ? @first_hpc[:link] : @first_recall[:link])
          @plugin.should_receive(:fetch_with_http).with(url).and_return(File.read(File.join(example_dir, File.basename(url))))
          example_file = File.join(example_dir, "page-#{rss_type}-1.html")
          assert(File.exist?(example_file), "Fixture fehlt: #{example_file}")
          @plugin.should_receive(:fetch_with_http).with(lang_cont[rss_type][:index]).and_return(File.read(example_file))
        end
      end
      @plugin.should_receive(:fetch_with_http).and_return("")
    end

    def test_recall_example
      setup_marktueberwachung
      first_page = Nokogiri::HTML(@plugin.fetch_with_http(ODDB::RssPlugin::RSS_URLS[:de][:recall][:index]))
      detail = first_page.xpath(".//div[@class='row']").first
      result = @plugin.detail_info(@host, detail, true)
      assert_equal("Chargenrückruf – Acne Crème plus Widmer", result[:title])
      @first_recall.each do |key, value|
        assert_equal(value, result[key])
      end
    end

    def test_hpc_example
      setup_marktueberwachung
      first_page = Nokogiri::HTML(@plugin.fetch_with_http(ODDB::RssPlugin::RSS_URLS[:de][:hpc][:index]))
      detail = first_page.xpath(".//div[@class='row']").first
      result = @plugin.detail_info(@host, detail, true)
      @first_hpc.each do |key, value|
        assert_equal(value, result[key], "key #{key} should match #{value}")
      end
    end

    def test_swissmedic_entries_of__with_recall
      setup_marktueberwachung
      to_test = @first_recall.clone
      entries = @plugin.update_recall_feed
      assert_equal(["de", "fr", "en"], entries.keys)
      assert_equal("Chargenrückruf – Acne Crème plus Widmer", entries["de"].first[:title])
      to_test.each do |key, value|
        assert_equal(value, entries["de"].first[key], "key #{key} should match #{value}")
      end
      assert_equal(10, entries["de"].length)
    end

    def test_swissmedic_entries_of__with_hpc
      setup_marktueberwachung
      entries = @plugin.update_hpc_feed
      @first_hpc.clone
      assert_equal(["de", "fr", "en"], entries.keys)
      assert_equal(12, entries["de"].length)
      assert_equal("DHPC - Dantrolen i.v., Injektionslösung", entries["de"].first[:title])
      assert_equal("DHPC – Cinryze 500 U (C1-INAKTIVATOR HUMAN)", entries["de"].last[:title])
      entries["de"].first
      @first_hpc.each do |key, value|
        assert_equal(value, entries["de"].first[key], "key #{key} should match #{value}")
      end
    end
  end
end
