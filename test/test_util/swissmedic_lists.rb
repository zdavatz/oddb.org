#!/usr/bin/env ruby

$: << File.expand_path("..", File.dirname(__FILE__))
$: << File.expand_path("../../src", File.dirname(__FILE__))

require "minitest/autorun"
require "minitest/mock"
require "util/swissmedic_lists"

# Swissmedic hat die Dateinamen der Listen innert zwei Tagen zweimal
# geaendert: am 01.12.2026 `zugelassene-packungen-ham_de_fr.<hash>.xlsx`, am
# Nachmittag des 02.12.2026 `Zugelassene_Packungen%20HAM_30112026.<hash>.xlsx`.
# Beide Schreibweisen muessen treffen, und die Nachbarn auf derselben Seite
# duerfen es nicht. Die Namen hier sind die echten von beiden Tagen.
class TestSwissmedicLists < Minitest::Test
  M = ODDB::SwissmedicLists

  ERSTER_DEZEMBER = %w[
    /dam/jcr:4ae7cc38/zugelassene-packungen-ham_de_fr.ea30273073a26b5b558a5b99a1b3bc8f.xlsx
    /dam/jcr:8a79b49d/erweiterte-arzneimittelliste-ham_de_fr.e7103a1befa3e7a9d1da88626eb18c74.xlsx
    /dam/jcr:19467883/erweiterte-arzneimittelliste-ham-oind-29022024_de_fr.1ebc3146e3f37134b5dbdf2aefd8fbc9.xlsx
    /dam/jcr:6ce9af31/co-marketing-nachbasis-ham_de_fr.54cd659cd35bacc2f5ca3a42e66b9106.xlsx
    /dam/jcr:d3075d52/liste-meldungen-11-vam_de_fr.c961be20973db39f9df568e4fc9f61ed.xlsx
    /dam/jcr:6b53f4f4/Zugelassene_Arzneimittel_HAM.d9f6edf51ab52a6c6e8407ac02bfb7bb.xlsx
  ]

  ZWEITER_DEZEMBER = %w[
    /dam/jcr:6b53f4f4/Zugelassene_Arzneimittel%20HAM_ind_30112026.01d418ae1b3f6fa17d1184f1ca39d8fa.xlsx
    /dam/jcr:8a79b49d/Erweiterte_Arzneimittelliste%20HAM_ind_30112026.8049a29c55c7369a4136018999c1396a.xlsx
    /dam/jcr:4ae7cc38/Zugelassene_Packungen%20HAM_30112026.08a751c3411ddb62bb80307ce5b7e124.xlsx
    /dam/jcr:27f4e827/Zugelassene_Arzneimittel%20HAM_oind_30112026.491e3f12389745da3643f3e5c02ff8cf.xlsx
    /dam/jcr:19467883/Erweiterte_Arzneimittelliste%20HAM_oind_30112026.32be669d28b9aa237e773252deb56631.xlsx
    /dam/jcr:6ce9af31/Co-Marketing_nachBasis%20HAM_30112026.624e9295339421bd3e1d07cbe843a228.xlsx
    /dam/jcr:d3075d52/11%20VAM%20Liste%20Meldungen%20HAM_30112026.dc9391ff62474ad97ddc9f7dd2f67414.xlsx
  ]

  def treffer(pattern, hrefs)
    hrefs.select { |href| pattern.match(M.normalize(href)) }
  end

  def test_normalize_unifies_the_separators
    assert_equal("zugelassene packungen ham 30112026.08a751c3411ddb62bb80307ce5b7e124.xlsx",
      M.normalize(ZWEITER_DEZEMBER[2]))
    assert_equal("zugelassene packungen ham de fr.ea30273073a26b5b558a5b99a1b3bc8f.xlsx",
      M.normalize(ERSTER_DEZEMBER[0]))
  end

  {
    PACKAGES: %w[zugelassene-packungen Zugelassene_Packungen],
    PREPARATIONS: %w[erweiterte-arzneimittelliste-ham_de_fr Erweiterte_Arzneimittelliste%20HAM_ind],
    COMARKETING: %w[co-marketing-nachbasis Co-Marketing_nachBasis],
    ART11_VAM: %w[liste-meldungen-11-vam 11%20VAM%20Liste%20Meldungen]
  }.each { |name, (alt, neu)|
    define_method("test_#{name.downcase}_finds_exactly_one_file_on_each_day") {
      pattern = M.const_get(name)
      erster = treffer(pattern, ERSTER_DEZEMBER)
      zweiter = treffer(pattern, ZWEITER_DEZEMBER)
      assert_equal(1, erster.size, "01.12.: #{erster.inspect}")
      assert_equal(1, zweiter.size, "02.12.: #{zweiter.inspect}")
      assert_includes(erster.first, alt)
      assert_includes(zweiter.first, neu)
    }
  }

  # Swissmedic sagte am 07.12.2026 zu, dass die Knoten-Adresse
  # `/dam/jcr:<uuid>` Bestand hat, auch wenn Ordner oder Dateiname wechseln.
  # Antwortet sie, wird die Uebersichtsseite gar nicht erst geladen.
  def test_download_url_prefers_the_stable_node
    seite = ->(*) { flunk "die Uebersichtsseite darf nicht geladen werden" }
    M.stub(:available?, true) {
      M.stub(:page, seite) {
        assert_equal(M::STABLE[M::PACKAGES], M.download_url(M::PACKAGES))
      }
    }
  end

  # Antwortet sie nicht, sucht der Resolver wie bisher auf der Seite.
  def test_download_url_falls_back_to_the_page
    html = Nokogiri::HTML(%(<a href="/dam/jcr:neu/Zugelassene_Packungen%20HAM_31122026.abc.xlsx">x</a>))
    M.stub(:available?, false) {
      M.stub(:page, html) {
        assert_equal("#{M::BASE_URL}/dam/jcr:neu/Zugelassene_Packungen%20HAM_31122026.abc.xlsx",
          M.download_url(M::PACKAGES))
      }
    }
  end

  def test_every_pattern_has_a_stable_node
    [M::PACKAGES, M::PREPARATIONS, M::COMARKETING, M::ART11_VAM].each { |pattern|
      assert_match(%r{\A#{Regexp.escape(M::BASE_URL)}/dam/jcr:\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z},
        M::STABLE[pattern], pattern.inspect)
    }
  end

  # Die Arzneimittelliste ohne Indikation steht direkt daneben und darf
  # nicht als Praeparateliste gelesen werden.
  def test_preparations_never_takes_the_list_without_indication
    alle = ERSTER_DEZEMBER + ZWEITER_DEZEMBER
    treffer(M::PREPARATIONS, alle).each { |href|
      refute_match(/oind/i, href)
    }
  end
end
