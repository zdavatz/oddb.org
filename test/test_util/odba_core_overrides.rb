#!/usr/bin/env ruby

$: << File.expand_path("..", File.dirname(__FILE__))
$: << File.expand_path("../../src", File.dirname(__FILE__))

require "minitest/autorun"
require "util/persistence"

# odba ueberschreibt Array#concat und Hash#merge/#merge!. Bis 1.2.3 nahm
# die Ueberschreibung genau ein Argument und keinen Block; seit 1.2.4 nicht
# mehr. Diese Tests halten das fuer oddb.org fest (geladen ueber persistence.rb).
#
# Bis 1.2.3: odba ueberschrieb Array#concat mit genau einem Argument. mechanize
# 2.14.3 ruft `@fields.concat(textareas, selects, keygens)`, und am
# 08.12.2026 um 05:01 starb daran der Fach-/Patientinfo-Import mit
# "wrong number of arguments (given 3, expected 1)".
class TestOdbaArrayConcatPatch < Minitest::Test
  def test_concat_takes_several_arrays
    a = [1]
    a.concat([2], [3, 4], [])
    assert_equal([1, 2, 3, 4], a)
  end

  def test_concat_still_takes_one
    a = [0]
    a.concat([9])
    assert_equal([0, 9], a)
  end

  def test_concat_without_arguments_changes_nothing
    a = [7]
    a.concat
    assert_equal([7], a)
  end

  # Wofuer odba das ueberhaupt ueberschreibt: ein Argument, das nur ein
  # Stellvertreter ist, wird ueber odba_instance aufgeloest - jetzt fuer jedes.
  def test_concat_resolves_each_argument_through_odba_instance
    stellvertreter = Object.new
    def stellvertreter.odba_instance
      [:echt]
    end
    a = []
    a.concat([:x], stellvertreter)
    assert_equal([:x, :echt], a)
  end

  # Hash#merge: die odba-Ueberschreibung nahm ein Argument und reichte
  # keinen Block weiter - ein Konflikt-Block wurde still ignoriert.
  def test_merge_passes_the_block_on
    h = {a: 1, b: 2}
    assert_equal({a: 1, b: 12}, h.merge({b: 10}) { |_key, alt, neu| alt + neu })
  end

  def test_merge_takes_several_hashes
    assert_equal({a: 1, b: 2, c: 3}, {a: 1}.merge({b: 2}, {c: 3}))
  end

  def test_merge_bang_passes_the_block_on
    h = {a: 1}
    h.merge!({a: 5}) { |_key, alt, neu| [alt, neu].max }
    assert_equal({a: 5}, h)
    h.merge!({a: 2}, {b: 3}) { |_key, alt, neu| alt }
    assert_equal({a: 5, b: 3}, h)
  end

  # mechanize 2.14.3 ist genau der Aufrufer, der es brauchte.
  def test_mechanize_parses_a_form
    require "mechanize"
    html = %(<html><body><form name="f"><textarea name="t"></textarea>) +
      %(<select name="s"><option>x</option></select></form></body></html>)
    page = Mechanize::Page.new(URI("http://x/"), {"content-type" => "text/html"},
      html, 200, Mechanize.new)
    assert_equal(%w[t s], page.form_with(name: "f").fields.map(&:name))
  end
end
