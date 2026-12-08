#!/usr/bin/env ruby

# Array#concat und Hash#merge/#merge! wieder mit beliebig vielen Argumenten
# und, bei merge, mit Block.
#
# odba 1.2.3 (lib/odba/stub.rb) ueberschreibt `Array#concat`, damit ein Stub
# als Argument aufgeloest wird:
#
#   alias :_odba_concat :concat
#   def concat(stub)
#     self._odba_concat(stub.odba_instance)
#   end
#
# Das nimmt genau **ein** Argument. Ruby-`concat` nimmt seit 2.4 beliebig
# viele, und mechanize 2.14.3 benutzt das in `Mechanize::Form#parse`:
#
#   @fields.concat(textareas, selects, keygens)
#
# Am 08.12.2026 um 05:01, dem ersten Lauf nach dem Gem-Update der Nacht
# (mechanize 2.14.0 -> 2.14.3 wegen zweier Dependabot-Warnungen), starb
# deshalb der Fach-/Patientinfo-Import in `TextInfoPlugin#get_aips_download_xml`
# (`form_with`) mit `wrong number of arguments (given 3, expected 1)`.
# odba kannte die Falle schon: unter SimpleCov laesst stub.rb `concat` aus,
# weil dort "given 2, expected 1" auftrat.
#
# Der richtige Ort fuer die Korrektur ist odba selbst (unser eigenes Gem).
# Bis eine neue Version draussen und gepinnt ist, steht sie hier: dieselbe
# Aufloesung je Argument, aber fuer alle. `_odba_concat` ist das
# urspruengliche `Array#concat`; fehlt der Alias (SimpleCov), hat odba nichts
# ueberschrieben, und es gibt nichts zu tun.

require "odba"

class Array
  if method_defined?(:_odba_concat)
    def concat(*others)
      _odba_concat(*others.map { |other| other.odba_instance })
    end
  end
end

# Dieselbe Falle im Hash-Teil von stub.rb, und dort die gefaehrlichere:
#
#   ["merge", "merge!", "replace"].each { |method|
#     def #{method}(stub) self._odba_#{method}(stub.odba_instance) end }
#
# `merge` und `merge!` nehmen seit Ruby 2.6 mehrere Hashes, und vor allem
# einen **Block**, der Konflikte aufloest. Die Ueberschreibung reicht keinen
# Block weiter - `h.merge(other) { |key, alt, neu| ... }` warf also keinen
# Fehler, sondern ignorierte den Block still und behielt immer den Wert von
# `other`. Gefunden beim Durchsehen von stub.rb am 08.12.2026, nicht an
# einem Vorfall. `replace` nimmt genau ein Argument und keinen Block und
# bleibt, wie odba es hat.
class Hash
  if method_defined?(:_odba_merge)
    def merge(*others, &block)
      _odba_merge(*others.map { |other| other.odba_instance }, &block)
    end
  end
  if method_defined?(:_odba_merge!)
    def merge!(*others, &block)
      _odba_merge!(*others.map { |other| other.odba_instance }, &block)
    end
  end
end
