# Przebudowa zakładki Mody — 2026-12-24

Zakres: biblioteka modów, wtyczki Skyrima, okno instalacji moda, narzędzia dla GTA San Andreas, GTA IV i Wiedźmina 3.

## Problemy i zmiany

| Problem | Zmiana |
| --- | --- |
| Trzy kolumny o stałej szerokości nie mieściły się w węższym oknie. | Lista zajmuje całą szerokość. Szczegóły są obok niej od 880 pt, a poniżej tej szerokości pod nią. |
| Stan wdrożenia był rzędem drobnych etykiet, a przy zmianach poza Boreal podawano tylko liczbę plików. | Pasek z liczbami i jedno powiadomienie z listą problemów oraz nazwami plików. |
| „Review Problems” działało tylko w Skyrimie. | „Pokaż wtyczki” pojawia się tylko wtedy, gdy prowadzi do problemu. |
| Tekst przy konflikcie kazał wdrożyć zmianę priorytetu, choć Boreal wdraża ją od razu. | Opis zgodny z działaniem, także przy przeciąganiu wierszy. |
| Okno instalacji mówiło, że mod do Skyrima nie trafi do gry przed wdrożeniem. W rzeczywistości trafia od razu. | Poprawny opis. Reguła jest w jednym miejscu: `ModInstallPreview.deploysImmediately`. |
| Pusta lista w każdej grze zachęcała do importu plików GTA i Dragon Age. | Lista formatów i wybór pliku zależą od gry. |
| Zaznaczenie kilku modów pokazywało szczegóły przypadkowego z nich. | Wspólne włączanie i wyłączanie zaznaczonych modów. |
| Konflikty były wykrywane od nowa dla każdego wiersza tabeli. | Raz na zmianę profilu (`ModLibrarySnapshot`). |
| Część tekstów była tylko po angielsku. | Osobny katalog `Mods.xcstrings` po angielsku i polsku. |

Wdrażanie w Skyrimie jest zablokowane, dopóki brakuje wymaganych wtyczek. Wcześniej przycisk był aktywny, ale kończył się błędem.

Zakładka korzysta ze wspólnych komponentów (`BorealStat`, `borealSurface`, `BorealStatusTone`). Jej własne elementy są w `ModComponents.swift`. Kolejka importu kilku archiwów, upuszczanie plików, odnośniki do Nexus Mods, wersja z nazwy archiwum i zmiana wszystkich widocznych modów działają jak wcześniej.

## Weryfikacja

- Zmiany przygotowano na Linuksie, bez Xcode. **Aplikacja nie została zbudowana ani uruchomiona**, a układ nie został obejrzany na ekranie.
- Typy we wszystkich plikach zakładki sprawdzono kompilatorem Swift 6.3 względem prawdziwych modeli, sygnatur `BorealStore` i atrap SwiftUI. Celowy błąd był wykrywany w każdym pliku zakładki. Tak samo sprawdzono menedżery modów, z atrapami bibliotek macOS. `BorealStore+Mods.swift`, `BorealStore+StoreTransfers.swift` i `StoreGameDetailView.swift` sprawdzono tylko składniowo.
- `ModLibraryTests` (6 testów filtrów, kolejności i stanu wdrożenia) i `ModNoteTests` (3 testy tłumaczenia zapisanych tekstów) przechodzą na Linuksie.

## Komunikaty

- Błędy menedżerów modów, instalatora FOMOD, XLiveLess i poprawki Wiedźmina 3 oraz okna błędów modów są w `Mods.xcstrings` po angielsku i polsku.
- Ostrzeżenia i wymagania są zapisywane w profilu, więc profil nadal przechowuje tekst angielski. `ModNote` tłumaczy go przy wyświetlaniu, także dla modów zainstalowanych wcześniej. Nowe ostrzeżenie zapisywane w profilu trzeba dodać do `ModNote`.
- Pozostałe błędy (uruchamianie gier, sklepy, zapisy, środowiska, komponenty) są w `Errors.xcstrings`. Kluczem jest tekst angielski: `String(localized: "…", table: "Errors")`. Kody wyjścia i HTTP wstawiaj jako `String(kod)`, bo liczby dostają separatory tysięcy.
- Po angielsku pozostają komunikaty samych narzędzi (na przykład 7-Zip) oraz nazwy nadawane wykrytym plikom, takie jak „External Skyrim files”.

## Do sprawdzenia na Macu

- Import kilku archiwów naraz i upuszczanie ich na zakładkę, także nad tabelą modów.
- Przeciąganie modów i wtyczek, także na przefiltrowanej liście.
- Menu wiersza i zaznaczanie kilku modów.
- Zakładka przy szerokości około 600, 900 i 1400 pt.
- Instalacja moda z opcjami wyboru (FOMOD).
- Okno błędu, na przykład po wybraniu uszkodzonego archiwum ZIP.
