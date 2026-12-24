# Przebudowa strony gry — 2026-12-24

Zakres: strona gry ze sklepu (nagłówek, Przegląd, Zgodność, Aktywność, Instalacja, Dodatkowa zawartość, Zapisy w chmurze, Oferty), galeria i podgląd multimediów oraz strona aplikacji dodanej ręcznie.

## Problemy i zmiany

| Problem | Zmiana |
| --- | --- |
| Boczna kolumna powtarzała te same informacje i akcje na każdej zakładce i zabierała miejsce treści. | Jedna kolumna treści. Najważniejsze liczby są w pasku nad treścią, a akcje w nagłówku i menu „…”. |
| Zakładki zawijały się do kilku rzędów. „Pliki” i „Dźwięk” powielały „Instalację”. | Jeden rząd z menu „Więcej”. Pliki i język dźwięku są w „Instalacji”. |
| Galeria była rzędem małych miniatur. | Mozaika z dużym pierwszym kadrem, zwiastunami na początku i licznikiem pozostałych. |
| Podgląd dzielił okno między obraz i opisy. | Jeden obraz na całe okno, pasek miniatur, sterowanie klawiaturą, ukrywanie paneli, zapis i kopiowanie, ponowienie po błędzie. |
| Zgodność mieszała ocenę, ustawienia i komponenty. | Kolejność według pytań gracza: werdykt, co zrobić przed grą, plan uruchomienia. Szczegóły techniczne są zwinięte. |
| Wykres aktywności przy dłuższych okresach był nieczytelny, a widok odświeżał się co sekundę bez uruchomionej gry. | Okresy od 90 dni są grupowane po tygodniu. Odświeżanie działa tylko podczas sesji. |
| Rozmiar plików na dysku był liczony przy każdym otwarciu gry. | Skan startuje dopiero w zakładce „Instalacja”. |
| Wstrzymana instalacja miała przycisk „W kolejce”; długi polski tytuł przycisku był ucinany. | Przycisk „Wznów” i szerokość dopasowana do tekstu. |
| Liczba graczy na Steam była pobierana, ale nigdzie nie była widoczna. | Pokazana w karcie szczegółów. |
| Strona ręcznie dodanej aplikacji pokazywała te same dane dwa razy. | Te same karty co na stronie gry, bez powtórzeń. |

## Czyszczenie danych — ważne

- „Usuń pobrane pliki” na stronie gry kasuje **wspólny** folder pobierania Boreal, czyli pliki wszystkich gier. Samo działanie się nie zmieniło, ale pozycja nazywa się teraz „Pobrane pliki wszystkich gier”, wymaga potwierdzenia i jest zablokowana podczas trwających operacji.
- „Usuń stare migawki” usuwa wszystkie migawki; komunikat mówi to wprost.
- „Odbuduj” pamięć shaderów robiło to samo co „Wyczyść”, ale bez pytania. Została jedna akcja z potwierdzeniem.

## Połączenie z przebudową na gałęzi głównej

Układ strony pochodzi z tej przebudowy. Z gałęzi głównej zostały:

- przelot okładki, stopniowe odsłanianie strony i wczytywanie danych dopiero po jego zakończeniu (`GamePagePresentation`),
- wąski pasek z główną akcją po przewinięciu nagłówka i suwający się znacznik zakładek,
- karta oceny gry, powód braku ceny, kody rabatowe i jeden wykres najniższej ceny,
- naprawa nieudanego uruchomienia (`LaunchFailureCard`) i osobny model sprawdzania gry GOG (`GOGBuildCheck`),
- informacja o niewdrożonych zmianach modów.

## Weryfikacja

- Zmiany przygotowano na Linuksie, bez Xcode. **Aplikacja nie została zbudowana ani uruchomiona**, a układ, kolory i animacje nie zostały obejrzane na ekranie.
- Składnia wszystkich zmienionych plików Swift: bez błędów.
- Typy w 15 plikach strony gry sprawdzono kompilatorem Swift 6.3 względem prawdziwych modeli, sygnatur `BorealStore` i ręcznie napisanych atrap SwiftUI, AppKit, Charts i AVKit. Atrapy nie zastępują SDK. Celowo wprowadzony błąd był wykrywany w każdym z tych plików. `ArtworkImagePipeline.swift` sprawdzono tylko składniowo.
- `GameDetailTests` (4 testy grupowania aktywności i gotowości gry) przechodzą na Linuksie.

## Do sprawdzenia na Macu

- Strona gry przy szerokości około 600, 900 i 1400 pt, w jasnym i ciemnym motywie.
- Menu „Więcej” w pasku zakładek przy wąskim oknie i po polsku.
- Podgląd multimediów: strzałki, spacja przy zwiastunie, dwukrotne kliknięcie, zapis i kopiowanie.
- Okna potwierdzenia i arkusze otwierane z menu „…”.
- Zakładka Mody: opis w `ModsRedesign-2026-12-24.md`.
