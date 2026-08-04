# 74_KSEM.pm

FHEM-Modul für den **Kostal Smart Energy Meter (KSEM)** – liest Netzbezug und Netzeinspeisung direkt über lokales **Modbus TCP**, ohne Cloud-Account, ohne Login, ohne zusätzliche CPAN-Pakete.

> Getestet mit: **Kostal Smart Energy Meter** (Firmware mit aktivierbarem Modbus-TCP-Slave)
> Registerkarte übernommen aus der Home-Assistant-Integration [ha-kostal-smartmeter](https://github.com/MeisterTR/ha-kostal-smartmeter) von MeisterTR
> Ergänzt das bestehende [73_Plenticore.pm](README.md) (Wechselrichter) um die Netzseite – ersetzt eine manuell gepflegte Excel-Tabelle für Bezug/Einspeisung/Whirlpool

---

## Inhalt

- [Funktionsweise](#funktionsweise)
- [Voraussetzungen](#voraussetzungen)
- [Installation](#installation)
- [Einrichtung](#einrichtung)
- [Attribute](#attribute)
- [Set-/Get-Befehle](#set--get-befehle)
- [Readings](#readings)
- [Beispiel-Konfiguration](#beispiel-konfiguration)
- [Whirlpool (manueller Zähler)](#whirlpool-manueller-zähler)
- [Webapp](#webapp)
- [Hintergrund: Modbus-Register](#hintergrund-modbus-register)
- [Troubleshooting](#troubleshooting)

---

## Funktionsweise

Das Modul verbindet sich direkt per **Modbus TCP (Port 502)** mit dem KSEM im Heimnetz. Kein Cloud-Account, kein Login, keine Session – Modbus-Holding-Register werden bei jedem Poll-Intervall roh gelesen und in Readings umgewandelt:

```
Modbus-TCP-Verbindung öffnen → Register 0-3 (Leistung) + 512-519 (Energie) lesen → decodieren → Readings schreiben → Verbindung schließen
```

Zusätzlich merkt sich das Modul **einmal pro Kalendermonat** (beim Monatswechsel) den aktuellen Zählerstand als `*_MonthEnd`-Reading. Damit entsteht in DbLog automatisch eine kompakte Monats-Zeitreihe – die Webapp bildet daraus per Differenzbildung die Monatswerte, genau wie früher die Spalte "Verbrauch" in der Excel aus der Spalte "Zählerstand" berechnet wurde.

---

## Voraussetzungen

- FHEM ab Version 6.x
- Perl-Module: `IO::Socket::INET`, `IO::Select` (beide Perl-Core, keine Installation nötig)
- KSEM im lokalen Netzwerk, **Modbus TCP Slave aktiviert**:
  Web-UI des KSEM öffnen → Einstellungen → **Modbus TCP** → Abschnitt **Slave** → **"Aktiviere TCP-Slave"** einschalten und speichern (TLS kann deaktiviert bleiben, das Modul spricht Klartext-Modbus)

---

## Installation

1. `74_KSEM.pm` in das FHEM-Modulverzeichnis kopieren:

```bash
cp 74_KSEM.pm /opt/fhem/FHEM/
```

2. Modul laden:

```
reload 74_KSEM
```

3. *(Optional)* Webapp installieren:

```bash
cp -r www/ksem /opt/fhem/www/
```

---

## Einrichtung

### Device anlegen

```
define KSEM_Smartmeter KSEM 192.168.178.XXX
# oder mit explizitem Port:
define KSEM_Smartmeter KSEM 192.168.178.XXX 502
```

Kein Passwort, kein weiterer Schritt nötig – das Modul beginnt sofort mit dem Polling.

### Intervall konfigurieren

```
attr KSEM_Smartmeter interval 60
```

---

## Attribute

| Attribut | Standard | Beschreibung |
|---|---|---|
| `interval` | `60` | Poll-Intervall in Sekunden |
| `timeout` | `3` | Modbus-Socket-Timeout in Sekunden |
| `disable` | `0` | `1` = alle Abfragen deaktivieren |
| `disabledForIntervals` | – | Abfragen in Zeitbereichen deaktivieren, z.B. `23:00-06:00` |
| `stateFormat` | – | Freie Formatierung des STATE-Wertes (FHEM-Standard) |
| `event-on-change-reading` | – | Nur bei Wertänderung Events erzeugen |

---

## Set-/Get-Befehle

| Befehl | Beschreibung |
|---|---|
| `set <name> update` | Sofortigen Datenabruf anstoßen |
| `get <name> update` | Sofortigen Datenabruf anstoßen |

---

## Readings

| Reading | Einheit | Beschreibung |
|---|---|---|
| `Power_Import` | W | Aktueller Netzbezug |
| `Power_Export` | W | Aktuelle Netzeinspeisung |
| `Energy_Import_Total` | kWh | Kumulierter Netzbezug seit Zähler-Inbetriebnahme (OBIS 1.8.0) |
| `Energy_Export_Total` | kWh | Kumulierte Netzeinspeisung seit Zähler-Inbetriebnahme (OBIS 2.8.0) |
| `Energy_Import_MonthEnd` | kWh | Zählerstand-Snapshot bei Monatswechsel (Bezug) |
| `Energy_Export_MonthEnd` | kWh | Zählerstand-Snapshot bei Monatswechsel (Einspeisung) |
| `MonthAnchor_YM` | – | Intern: Jahr-Monat des letzten Snapshots (nicht für Auswertung verwenden) |
| `lastUpdate` | – | Zeitstempel des letzten erfolgreichen Abrufs |

> Die `*_MonthEnd`-Readings entstehen erst ab dem ersten Monatswechsel **nach** Inbetriebnahme des Moduls – kein Backfill vergangener Monate.

---

## Beispiel-Konfiguration

```perl
define KSEM_Smartmeter KSEM 192.168.178.XXX

attr KSEM_Smartmeter alias Kostal Smartmeter
attr KSEM_Smartmeter interval 60
attr KSEM_Smartmeter room 90_System_PvAnlage
attr KSEM_Smartmeter event-on-change-reading Power_Import,Power_Export,Energy_Import_Total,Energy_Export_Total
```

---

## Whirlpool (manueller Zähler)

Der Whirlpool hängt an einem einfachen Eltako-Zähler ohne IoT-Anbindung und lässt sich nicht automatisch auslesen. Damit er trotzdem im Dashboard/Export auftaucht, als Dummy-Device anlegen:

```perl
define Whirlpool_Zaehler dummy
attr Whirlpool_Zaehler room 90_System_PvAnlage
```

Einmal pro Monat den aktuellen Zählerstand eintragen – **`setreading`, nicht `set`**: FHEMs `dummy`-Modul schreibt bei `set <name> <cmd> <wert>` standardmäßig immer in die Reading `state` (als Text `"<cmd> <wert>"`), nicht in eine eigene Reading. `setreading` schreibt dagegen direkt und unabhängig vom Set-Mechanismus in eine benannte, numerische Reading:

```
setreading Whirlpool_Zaehler Zaehlerstand <kWh-Wert>
```

> Kein `setList`-Attribut setzen – das würde im FHEMWEB-Frontend einen "Set"-Button anzeigen, der wieder den falschen (`state`-schreibenden) Weg nimmt.

---

## Webapp

Unter `www/ksem/index.html` liegt eine Single-File-Webapp mit:

- **Live-Statusleiste**: aktueller Netzbezug/-einspeisung
- **Monats-Charts** (Balkendiagramm, ein Chart pro Größe): Bezug, Einspeisung, Whirlpool – Jahre als Farbverlauf (heller = älter, kräftiger = aktuelles Jahr)
- **Monatstabelle** mit allen Werten
- **CSV-Export**-Button (Excel-kompatibel, `;`-getrennt, deutsches Zahlenformat)

### Webapp installieren

```bash
cp -r www/ksem /opt/fhem/www/
```

Aufruf im Browser:

```
http://<fhem-ip>:8083/fhem/www/ksem/index.html
```

Beim ersten Aufruf über das Einstellungs-Icon (⚙) konfigurieren:
- **FHEM URL**: z.B. `/fhem` (selber Host)
- **DbLog-Device**: `DBLOG`
- **KSEM-Device**: `KSEM_Smartmeter`
- **Whirlpool-Device / -Reading**: `Whirlpool_Zaehler` / `Zaehlerstand`
- **Daten seit**: Startdatum für den DbLog-Abruf, z.B. `2020-01-01`

Die Einstellungen werden im Browser-`localStorage` gespeichert.

---

## Hintergrund: Modbus-Register

Registerkarte identisch zur Home-Assistant-Integration [ha-kostal-smartmeter](https://github.com/MeisterTR/ha-kostal-smartmeter) (`custom_components/ksem/modbus_map.py`), OBIS-kodierte Holding-Register, big-endian:

| Register | Name | OBIS | Typ | Scale | Einheit |
|---|---|---|---|---|---|
| 0 | Active Power+ | 1-0:1.4.0 | uint32 | 0.1 | W (Bezug aktuell) |
| 2 | Active Power- | 1-0:2.4.0 | uint32 | 0.1 | W (Einspeisung aktuell) |
| 512 | Active energy+ | 1-0:1.8.0 | uint64 | 0.1 | Wh (Bezug gesamt) |
| 516 | Active energy- | 1-0:2.8.0 | uint64 | 0.1 | Wh (Einspeisung gesamt) |

Modbus-TCP-Request (Function Code `0x03`, Read Holding Registers), reines Perl-Core ohne Zusatzpakete:

```
MBAP-Header:  TransactionId(2) ProtocolId(2)=0 Length(2)=6 UnitId(1)=1
PDU:          FunctionCode(1)=0x03 StartAddr(2) Quantity(2)
```

Die Energie-Register sind `uint64`, big-endian über 4 Register (8 Byte) – Dekodierung per `unpack('Q>', pack('n4', @regs))`.

---

## Troubleshooting

**Verbindung wird sofort getrennt (`Connection reset`), obwohl Port 502 offen ist:**
Modbus-TCP-Slave im KSEM ist nicht aktiviert. Web-UI → Einstellungen → Modbus TCP → Slave → "Aktiviere TCP-Slave" einschalten, speichern, erneut versuchen.

**Werte wirken unplausibel im Vergleich zur Excel/Netzbetreiber-Abrechnung:**
Der KSEM misst am selben Netzanschlusspunkt, hat aber einen eigenen Zähler-Startpunkt (anderes Inbetriebnahmedatum als der Netzbetreiber-Zähler). Absolutwerte weichen daher ab – für die Monatsauswertung zählen nur die **Differenzen**, nicht die absoluten Zählerstände.

---

## Lizenz

GPL v2 – siehe [LICENSE](LICENSE)

## Verwandte Module / Links

- [73_Plenticore.pm](https://github.com/eckonator/FHEM-Plenticore) – FHEM-Modul für den Kostal Plenticore Wechselrichter
- [ha-kostal-smartmeter](https://github.com/MeisterTR/ha-kostal-smartmeter) – Home-Assistant-Integration (Quelle der Modbus-Registerkarte)
- [Kostal Developer Portal](https://www.kostal-solar-electric.com/) – Offizielle Kostal-Dokumentation
