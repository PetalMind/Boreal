# Przegląd UX biblioteki i nawigacji — 2026-12-23

Zakres: okno główne, pasek boczny, biblioteka (siatka, lista, filtry, stany puste), menu i wejście do ustawień oraz polskie teksty głównych ekranów.

## Problemy i zmiany

| Problem | Zmiana |
| --- | --- |
| Pasek boczny podświetlał dwa wiersze naraz, a sklepy powtarzały się w pasku, filtrach, menu i grupowaniu. | Każdy wiersz to jeden zakres (`LibraryScope`) z liczbą gier. Zakres jest zapamiętywany. |
| Dwa stałe rzędy filtrów; aktywnego filtra sklepu nie dało się zdjąć w widocznym miejscu. | Jeden rząd z liczbą wyników dla każdego filtra i wspólnym czyszczeniem. |
| W Ulubionych brakowało sortowania i zmiany układu. | Ten sam pasek narzędzi we wszystkich zakresach, z odwracaniem kolejności i trzema rozmiarami okładek. |
| Lista nie miała zaznaczania, sortowania kolumn ani ulubionych. | Natywna tabela; nagłówki i menu sortowania zmieniają to samo ustawienie. |
| „Usuń z biblioteki” było nieodwracalne. | Zakres „Ukryte” z przywracaniem. |
| Nieudane wyszukiwanie w Ulubionych mówiło, że nie ma ulubionych. | Osobne komunikaty dla pustego zakresu, wyszukiwania i filtrów. |
| Uruchomiona gra miała stan „Zainstalowana”; podpis na ciemnej okładce ginął w jasnym motywie. | Karta pokazuje faktyczny stan, a nakładka karty zawsze używa ciemnego schematu kolorów. |
| Lista „wymaga uwagi” po cichu ucinała pozycje. | Trzy pozycje i przycisk z pełną liczbą. |
| Ustawienia były zagnieżdżonym widokiem dzielonym w oknie głównym; dwa przyciski używały nieaktualnego selektora AppKit. | Osobne okno ustawień, otwierane od razu na właściwej kategorii. |
| Drugie menu „Widok”, brak skrótów do wyszukiwania i odświeżania. | Polecenia w systemowym menu; ⌘F, ⌘R i ⌘[. |
| Filtrowanie liczone kilka razy na jedno odświeżenie paska bocznego. | Wspólna pamięć projekcji, liczników i filtrów. |

## Weryfikacja

- Zmiany przygotowano na Linuksie, bez Xcode. **Aplikacja nie została zbudowana ani uruchomiona**, a układ i kolory nie zostały obejrzane na ekranie.
- Składnia wszystkich zmienionych plików Swift: bez błędów.
- Typy w widokach biblioteki i oknie głównym sprawdzono kompilatorem Swift 6.3 względem ręcznie napisanych atrap SwiftUI i AppKit. Atrapy nie zastępują SDK.
- Logika biblioteki uruchomiona na Linuksie: 8 nowych testów z `LibraryPresentationTests` przechodzi.
- Z 7 istniejących testów projekcji 3 nie przechodzą i tak samo nie przechodziły przed zmianami: `metadataOnlyStoreLinkRemainsCustomInstalled`, `libraryProjectionSearchesMetadataAndCombinesFilterCategories`, `libraryProjectionKeepsStoreMetadataForGameLinkedToApplication`. Prawdopodobnie opisują zachowanie sprzed zmian w modelu instalacji.

## Do sprawdzenia na Macu

Build i pełne testy, jasny i ciemny motyw, najmniejsza szerokość okna, obsługa klawiaturą i VoiceOver, duża biblioteka w obu układach.
