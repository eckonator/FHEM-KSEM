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
Modbus-TCP-Verbindung öffnen → Register 0-3 (Leistung) + 512-519 (Energie) + 40/80/120 (Phasen L1-L3) lesen → decodieren → Readings schreiben → Verbindung schließen
```

Optional (per Attribut zuschaltbar, siehe [Attribute](#attribute)) werden zusätzlich die Register für **Plenticore-Wechselrichter/Batterie** und **Enector-Wallbox** gelesen – diese hängen laut Registerkarte am selben Modbus-TCP-Endpunkt wie der Zähler selbst (der KSEM reicht sie als Teil des lokalen Kostal-Energiesystems durch), es ist also keine zweite Verbindung/IP nötig.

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
| `enablePlenticore` | `0` | `1` = zusätzlich Plenticore-Wechselrichter/Batterie-Register lesen. **Nur aktivieren, wenn tatsächlich ein Plenticore im lokalen Kostal-System hängt** – sonst läuft bei jedem Poll-Zyklus ein Modbus-Read ins Leere (Timeout/Exception, wird zwar geloggt und übersprungen, kostet aber unnötig Zeit). |
| `enableEnector` | `0` | `1` = zusätzlich Enector-Wallbox-Register lesen. Gleicher Hinweis wie bei `enablePlenticore` – nur mit tatsächlich vorhandener Wallbox aktivieren. |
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
| `Power_Import_L1` / `_L2` / `_L3` | W | Netzbezug je Phase |
| `Power_Export_L1` / `_L2` / `_L3` | W | Netzeinspeisung je Phase |
| `Current_L1` / `_L2` / `_L3` | A | Strom je Phase |
| `Voltage_L1` / `_L2` / `_L3` | V | Spannung je Phase |
| `lastUpdate` | – | Zeitstempel des letzten erfolgreichen Abrufs |

> Die `*_MonthEnd`-Readings entstehen erst ab dem ersten Monatswechsel **nach** Inbetriebnahme des Moduls – kein Backfill vergangener Monate.

### Nur bei `enablePlenticore = 1`

| Reading | Einheit | Beschreibung |
|---|---|---|
| `Plenticore_GridPowerTotal` | W | Netzleistung gesamt |
| `Plenticore_InverterPowerAC` | W | Wechselrichter-Ausgangsleistung (AC) |
| `Plenticore_PVPowerDC` | W | PV-Leistung (DC) |
| `Plenticore_HomeConsumption` | W | Hausverbrauch gesamt |
| `Plenticore_BatteryPower` | W | Batterie Lade-/Entladeleistung (Vorzeichen ungeprüft, siehe Hinweis unten) |
| `Plenticore_BatterySoC` | % | Batterie-Ladezustand |
| `Plenticore_HomeConsumptionFromPV` | W | Hausverbrauch aus PV |
| `Plenticore_HomeConsumptionFromBattery` | W | Hausverbrauch aus Batterie |
| `Plenticore_HomeConsumptionFromGrid` | W | Hausverbrauch aus Netz |
| `Plenticore_ActiveChargeMode` | – | Aktiver Lademodus (Rohwert, Bedeutung nicht dokumentiert) |
| `Plenticore_WallboxChargePowerTotal` / `_PV` / `_Battery` / `_Grid` | W | Summierte Wallbox-Ladeleistung, aufgeschlüsselt nach Quelle |
| `Plenticore_InverterControlValue` | W | Summe Wechselrichter-Steuerwerte |
| `Plenticore_CurtailmentActive` | – | Abregelung aktiv (0/1) |

> Diese Register sind nicht offiziell von Kostal dokumentiert, sondern aus der HA-Integration übernommen und ungetestet – insbesondere Vorzeichen/Skalierung bei `Plenticore_BatteryPower` bitte gegen ein echtes Gerät verifizieren. Für ausführlichere Wechselrichter-Readings gibt es außerdem das dedizierte [73_Plenticore.pm](https://github.com/eckonator/FHEM-Plenticore).

### Nur bei `enableEnector = 1`

| Reading | Einheit | Beschreibung |
|---|---|---|
| `Enector_Status` | – | Ladestatus als Zahl (0-7) |
| `Enector_Status_Text` | – | Ladestatus als Text (`Unbekannt`, `Offline`, `Verbunden`, `Pausiert`, `Probing`, `Ladend`, `Kommunikationsfehler`, `Service Mode`) |
| `Enector_Current_L1` | A | Ladestrom Phase L1 |
| `Enector_ChargePower` | W | Aktuelle Ladeleistung |
| `Enector_ChargedEnergy` | Wh | Geladene Energie (kumuliert) |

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
| 40/80/120 | Active Power+ (L1/L2/L3) | 1-0:21/41/61.4.0 | uint32 | 0.1 | W je Phase |
| 42/82/122 | Active Power- (L1/L2/L3) | 1-0:22/42/62.4.0 | uint32 | 0.1 | W je Phase |
| 60/100/140 | Current (L1/L2/L3) | 1-0:31/51/71.4.0 | uint32 | 0.001 | A je Phase |
| 62/102/142 | Voltage (L1/L2/L3) | 1-0:32/52/72.4.0 | uint32 | 0.001 | V je Phase |
| 512 | Active energy+ | 1-0:1.8.0 | uint64 | 0.1 | Wh (Bezug gesamt) |
| 516 | Active energy- | 1-0:2.8.0 | uint64 | 0.1 | Wh (Einspeisung gesamt) |

Optional, nur mit `enablePlenticore=1` bzw. `enableEnector=1` (Details siehe [Readings](#readings)):

| Register | Name | Typ | Scale | Einheit |
|---|---|---|---|---|
| 40972-41012 | Plenticore-Block (Netz/Wechselrichter/PV/Batterie/Wallbox, sparse) | int32/uint32/uint16 | meist 1 | W / % |
| 49206 | Enector_status | uint64 | 1 | Enum |
| 49218 | Enector_L1 | uint32 | 0.001 | A |
| 49246 | Enector_Ladeleistung | uint64 | 0.001 | W |
| 49254 | Enector_geladene_Energie | uint64 | 0.001 | Wh |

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

**Log zeigt wiederholt `Modbus read failed (Plenticore, ...)` oder `Modbus read failed (Enector, ...)`:**
Das Attribut `enablePlenticore` bzw. `enableEnector` ist gesetzt, aber im lokalen Kostal-System hängt kein entsprechendes Gerät – der Read läuft bei jedem Poll-Zyklus in einen Timeout/eine Modbus-Exception. Attribut wieder auf `0` setzen (oder löschen), dann entfällt der Read komplett. Die restlichen Readings (Zähler, Phasen) sind davon nicht betroffen.

---

## Lizenz

GPL v2 – siehe [LICENSE](LICENSE)

## Verwandte Module / Links

- [73_Plenticore.pm](https://github.com/eckonator/FHEM-Plenticore) – FHEM-Modul für den Kostal Plenticore Wechselrichter
- [ha-kostal-smartmeter](https://github.com/MeisterTR/ha-kostal-smartmeter) – Home-Assistant-Integration (Quelle der Modbus-Registerkarte)
- [Kostal Developer Portal](https://www.kostal-solar-electric.com/) – Offizielle Kostal-Dokumentation
