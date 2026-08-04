################################################################################
# $Id: 74_KSEM.pm 00001 2026-08-04 00:00:00Z markus $
#
# FHEM module for the Kostal Smart Energy Meter (KSEM)
# Reads cumulative grid import/export energy (and live power) directly via
# local Modbus TCP (port 502) - no cloud, no REST login, no extra CPAN deps.
#
# Register map derived from the Modbus documentation used by the
# Home Assistant integration https://github.com/MeisterTR/ha-kostal-smartmeter
# (custom_components/ksem/modbus_map.py), OBIS-coded holding registers:
#   512  Active energy+ (1-0:1.8.0*255)  uint64  scale 0.1  Wh  -> Bezug gesamt
#   516  Active energy- (1-0:2.8.0*255)  uint64  scale 0.1  Wh  -> Einspeisung gesamt
#   0    Active Power+  (1-0:1.4.0*255)  uint32  scale 0.1  W   -> Bezug aktuell
#   2    Active Power-  (1-0:2.4.0*255)  uint32  scale 0.1  W   -> Einspeisung aktuell
#
# Per-phase block (identical layout, offset 40 for L1, 80 for L2, 120 for L3):
#   +0   Active Power+ (Ln)  uint32  scale 0.1    W  -> Bezug aktuell (Phase)
#   +2   Active Power- (Ln)  uint32  scale 0.1    W  -> Einspeisung aktuell (Phase)
#   +20  Current (Ln)        uint32  scale 0.001  A
#   +22  Voltage (Ln)        uint32  scale 0.001  V
#
# Optional blocks (attributes enablePlenticore / enableEnector, default off -
# these registers only answer if the matching device is actually part of the
# local Kostal system; on a bare KSEM the read fails and is skipped, see
# KSEM_UpdateData). Same Modbus TCP connection/host as the meter itself -
# Plenticore inverter and Enector wallbox data is aggregated through the KSEM.
#
# Plenticore block, sparse, read as one 40972..41012 span (41 registers):
#   40972  Grid power Total                  int32   W
#   40974  Sum output inverter AC            int32   W
#   40976  Sum pv power inverter DC          int32   W
#   40982  Home consumption                  int32   W
#   40984  Sum battery charge/discharge DC   int32   W
#   40986  System state of charge            uint16  %
#   40988  Home consumption from PV          uint32  W
#   40990  Home consumption from battery     uint32  W
#   40992  Home consumption from grid        uint32  W
#   40994  Active charge mode                uint16  -
#   40996  Sum wallbox charge power total    uint32  W
#   40998  Sum wallbox charge power PV       uint32  W
#   41000  Sum wallbox charge power battery  uint32  W
#   41002  Sum wallbox charge power grid     uint32  W
#   41010  Sum inverter control values       uint32  W
#   41012  Curtailment active                uint16  -
#
# Enector block, sparse, read as one 49206..49257 span (52 registers):
#   49206  Enector_status             uint64  scale 1      -    (enum, see %KSEM_ENECTOR_STATUS)
#   49218  Enector_L1                 uint32  scale 0.001   A
#   49246  Enector_Ladeleistung       uint64  scale 0.001   W
#   49254  Enector_geladene_Energie   uint64  scale 0.001   Wh
#
# This file is part of fhem.
# Fhem is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 2 of the License, or
# (at your option) any later version.
################################################################################

package main;

use strict;
use warnings;
use IO::Socket::INET;
use IO::Select;
use Time::HiRes qw(gettimeofday);
use POSIX       qw(strftime);

my $KSEM_VERSION = "1.0.0";
my $KSEM_UNIT_ID = 1;      # Modbus unit/slave id, fixed on the KSEM

# Enector wallbox status enum (register 49206), per modbus_map.py
my %KSEM_ENECTOR_STATUS = (
    0 => 'Unbekannt',
    1 => 'Offline',
    2 => 'Verbunden',
    3 => 'Pausiert',
    4 => 'Probing',
    5 => 'Ladend',
    6 => 'Kommunikationsfehler',
    7 => 'Service Mode',
);

################################################################################
# Initialize
################################################################################

sub KSEM_Initialize {
    my ($hash) = @_;
    $hash->{DefFn}   = \&KSEM_Define;
    $hash->{UndefFn} = \&KSEM_Undef;
    $hash->{SetFn}   = \&KSEM_Set;
    $hash->{GetFn}   = \&KSEM_Get;
    $hash->{AttrFn}  = \&KSEM_Attr;
    $hash->{AttrList} =
        "interval " .
        "timeout " .
        "disable:1,0 " .
        "disabledForIntervals " .
        "enablePlenticore:1,0 " .
        "enableEnector:1,0 " .
        $readingFnAttributes;
    return;
}

################################################################################
# Define - define <name> KSEM <ip> [<port>]
################################################################################

sub KSEM_Define {
    my ($hash, $def) = @_;
    my @a = split /\s+/, $def;
    return "Usage: define <name> KSEM <ip> [<port>]" if @a < 3;

    my $name = $a[0];
    $hash->{IP}      = $a[2];
    $hash->{PORT}    = $a[3] // 502;
    $hash->{VERSION} = $KSEM_VERSION;
    $hash->{NOTIFYDEV} = 'global';

    RemoveInternalTimer($hash);
    readingsSingleUpdate($hash, 'state', 'initializing', 1);
    InternalTimer(gettimeofday() + 2, \&KSEM_UpdateData, $hash);
    return;
}

sub KSEM_Undef {
    my ($hash) = @_;
    RemoveInternalTimer($hash);
    return;
}

sub KSEM_Set {
    my ($hash, $name, $cmd, @args) = @_;
    return KSEM_UpdateData($hash) if $cmd eq 'update';
    return "Unknown argument $cmd, choose one of update:noArg";
}

sub KSEM_Get {
    my ($hash, $name, $cmd) = @_;
    return KSEM_UpdateData($hash) if $cmd eq 'update';
    return "Unknown argument $cmd, choose one of update:noArg";
}

sub KSEM_Attr {
    my ($cmd, $name, $attr, $val) = @_;
    my $hash = $defs{$name};
    return unless $hash;

    if ($attr eq 'disable') {
        if ($cmd eq 'set' && $val) {
            RemoveInternalTimer($hash);
            readingsSingleUpdate($hash, 'state', 'disabled', 1);
        } else {
            InternalTimer(gettimeofday() + 1, \&KSEM_UpdateData, $hash);
        }
    }
    if ($attr eq 'interval' && $cmd eq 'set') {
        RemoveInternalTimer($hash, \&KSEM_UpdateData);
        InternalTimer(gettimeofday() + ($val // 60), \&KSEM_UpdateData, $hash);
    }
    return;
}

sub KSEM_IsDisabled {
    my ($hash) = @_;
    return IsDisabled($hash->{NAME});
}

sub KSEM_ScheduleUpdate {
    my ($hash) = @_;
    my $delay = AttrVal($hash->{NAME}, 'interval', 60);
    RemoveInternalTimer($hash, \&KSEM_UpdateData);
    InternalTimer(gettimeofday() + $delay, \&KSEM_UpdateData, $hash);
}

################################################################################
# Raw Modbus TCP - read holding registers (function code 0x03)
# Blocking, short-timeout socket - acceptable here since the KSEM is on the
# LAN and answers within a few ms; avoids pulling in an async Modbus client.
################################################################################

sub KSEM_ModbusReadRegisters {
    my ($ip, $port, $startAddr, $count, $timeout) = @_;

    my $sock = IO::Socket::INET->new(
        PeerAddr => $ip,
        PeerPort => $port,
        Proto    => 'tcp',
        Timeout  => $timeout,
    ) or return (undef, "connect failed: $!");

    my $sel = IO::Select->new($sock);

    # MBAP header: transactionId=1, protocolId=0, length=6 (unitId+PDU)
    # PDU: functionCode=0x03, startAddr, quantity
    my $req = pack('nnnCCnn', 1, 0, 6, $KSEM_UNIT_ID, 0x03, $startAddr, $count);

    unless ($sel->can_write($timeout)) {
        $sock->close();
        return (undef, "write timeout");
    }
    $sock->send($req);

    unless ($sel->can_read($timeout)) {
        $sock->close();
        return (undef, "read timeout");
    }

    my $resp = '';
    $sock->recv($resp, 512);
    $sock->close();

    return (undef, "empty response") unless length($resp) >= 9;

    my (undef, undef, undef, undef, $fc, $byteCount) = unpack('nnnCCC', $resp);
    if ($fc != 0x03) {
        return (undef, sprintf("Modbus exception, function code 0x%02x", $fc));
    }
    return (undef, "short response ($byteCount bytes expected)")
        if length($resp) < 9 + $byteCount;

    my @regs = unpack('n*', substr($resp, 9, $byteCount));
    return (\@regs, undef);
}

# Concatenate 4 big-endian 16-bit registers into an unsigned 64-bit integer.
sub KSEM_DecodeUint64 {
    my (@regs) = @_;
    return unpack('Q>', pack('n4', @regs));
}

sub KSEM_DecodeInt32 {
    my (@regs) = @_;
    return unpack('l>', pack('n2', @regs));
}

sub KSEM_DecodeUint32 {
    my (@regs) = @_;
    return unpack('L>', pack('n2', @regs));
}

################################################################################
# UpdateData - reads registers 0-3 (live power) and 512-519 (cumulative energy)
################################################################################

sub KSEM_UpdateData {
    my ($hash) = @_;
    my $name = $hash->{NAME};

    return if KSEM_IsDisabled($hash);
    RemoveInternalTimer($hash, \&KSEM_UpdateData);

    my $timeout = AttrVal($name, 'timeout', 3);

    my ($powerRegs, $err1) = KSEM_ModbusReadRegisters($hash->{IP}, $hash->{PORT}, 0, 4, $timeout);
    my ($energyRegs, $err2) = KSEM_ModbusReadRegisters($hash->{IP}, $hash->{PORT}, 512, 8, $timeout);

    if (!$powerRegs || !$energyRegs) {
        my $err = $err1 // $err2 // 'unknown error';
        Log3($name, 2, "$name: Modbus read failed - $err");
        readingsSingleUpdate($hash, 'state', "error: $err", 1);
        KSEM_ScheduleUpdate($hash);
        return;
    }

    my $powerImport = KSEM_DecodeInt32(@{$powerRegs}[0..1]) * 0.1;   # W, Bezug
    my $powerExport = KSEM_DecodeInt32(@{$powerRegs}[2..3]) * 0.1;   # W, Einspeisung

    my $energyImportWh = KSEM_DecodeUint64(@{$energyRegs}[0..3]) * 0.1;  # Wh, Bezug gesamt
    my $energyExportWh = KSEM_DecodeUint64(@{$energyRegs}[4..7]) * 0.1;  # Wh, Einspeisung gesamt
    my $importKwh = $energyImportWh / 1000;
    my $exportKwh = $energyExportWh / 1000;

    readingsBeginUpdate($hash);
    readingsBulkUpdate($hash, 'Power_Import',        sprintf('%.1f', $powerImport));
    readingsBulkUpdate($hash, 'Power_Export',        sprintf('%.1f', $powerExport));
    readingsBulkUpdate($hash, 'Energy_Import_Total',  sprintf('%.3f', $importKwh));
    readingsBulkUpdate($hash, 'Energy_Export_Total',  sprintf('%.3f', $exportKwh));

    # ── Per-phase (L1/L2/L3) ────────────────────────────────────────────────
    # One read per phase covering the whole Power/Current/Voltage block; a
    # failed read only skips that phase for this cycle instead of aborting
    # the whole update (total readings above are already secured).
    for my $phase (
        { label => 'L1', addr => 40 },
        { label => 'L2', addr => 80 },
        { label => 'L3', addr => 120 },
    ) {
        my ($regs, $errP) = KSEM_ModbusReadRegisters($hash->{IP}, $hash->{PORT}, $phase->{addr}, 24, $timeout);
        if (!$regs) {
            Log3($name, 2, "$name: Modbus read failed ($phase->{label}) - $errP");
            next;
        }
        my $p = $phase->{label};
        my $phasePowerImport = KSEM_DecodeInt32(@{$regs}[0..1]) * 0.1;
        my $phasePowerExport = KSEM_DecodeInt32(@{$regs}[2..3]) * 0.1;
        my $phaseCurrent     = KSEM_DecodeUint32(@{$regs}[20..21]) * 0.001;
        my $phaseVoltage     = KSEM_DecodeUint32(@{$regs}[22..23]) * 0.001;

        readingsBulkUpdate($hash, "Power_Import_$p", sprintf('%.1f', $phasePowerImport));
        readingsBulkUpdate($hash, "Power_Export_$p", sprintf('%.1f', $phasePowerExport));
        readingsBulkUpdate($hash, "Current_$p",      sprintf('%.3f', $phaseCurrent));
        readingsBulkUpdate($hash, "Voltage_$p",      sprintf('%.1f', $phaseVoltage));
    }

    # ── Plenticore (optional, off by default) ──────────────────────────────
    # Only present if a Plenticore inverter/battery is part of the local
    # Kostal system; on a bare KSEM this read fails (Modbus exception or
    # timeout) and is simply skipped, same as a missing phase above.
    if (AttrVal($name, 'enablePlenticore', 0)) {
        my ($regs, $errPc) = KSEM_ModbusReadRegisters($hash->{IP}, $hash->{PORT}, 40972, 41, $timeout);
        if ($regs) {
            readingsBulkUpdate($hash, 'Plenticore_GridPowerTotal',            KSEM_DecodeInt32(@{$regs}[0..1]));
            readingsBulkUpdate($hash, 'Plenticore_InverterPowerAC',           KSEM_DecodeInt32(@{$regs}[2..3]));
            readingsBulkUpdate($hash, 'Plenticore_PVPowerDC',                 KSEM_DecodeInt32(@{$regs}[4..5]));
            readingsBulkUpdate($hash, 'Plenticore_HomeConsumption',           KSEM_DecodeInt32(@{$regs}[10..11]));
            readingsBulkUpdate($hash, 'Plenticore_BatteryPower',              KSEM_DecodeInt32(@{$regs}[12..13]));
            readingsBulkUpdate($hash, 'Plenticore_BatterySoC',                $regs->[14]);
            readingsBulkUpdate($hash, 'Plenticore_HomeConsumptionFromPV',     KSEM_DecodeUint32(@{$regs}[16..17]));
            readingsBulkUpdate($hash, 'Plenticore_HomeConsumptionFromBattery', KSEM_DecodeUint32(@{$regs}[18..19]));
            readingsBulkUpdate($hash, 'Plenticore_HomeConsumptionFromGrid',   KSEM_DecodeUint32(@{$regs}[20..21]));
            readingsBulkUpdate($hash, 'Plenticore_ActiveChargeMode',          $regs->[22]);
            readingsBulkUpdate($hash, 'Plenticore_WallboxChargePowerTotal',   KSEM_DecodeUint32(@{$regs}[24..25]));
            readingsBulkUpdate($hash, 'Plenticore_WallboxChargePowerPV',      KSEM_DecodeUint32(@{$regs}[26..27]));
            readingsBulkUpdate($hash, 'Plenticore_WallboxChargePowerBattery', KSEM_DecodeUint32(@{$regs}[28..29]));
            readingsBulkUpdate($hash, 'Plenticore_WallboxChargePowerGrid',    KSEM_DecodeUint32(@{$regs}[30..31]));
            readingsBulkUpdate($hash, 'Plenticore_InverterControlValue',      KSEM_DecodeUint32(@{$regs}[38..39]));
            readingsBulkUpdate($hash, 'Plenticore_CurtailmentActive',         $regs->[40]);
        } else {
            Log3($name, 3, "$name: Modbus read failed (Plenticore, enablePlenticore set but no device present?) - $errPc");
        }
    }

    # ── Enector wallbox (optional, off by default) ─────────────────────────
    if (AttrVal($name, 'enableEnector', 0)) {
        my ($regs, $errEn) = KSEM_ModbusReadRegisters($hash->{IP}, $hash->{PORT}, 49206, 52, $timeout);
        if ($regs) {
            my $status = KSEM_DecodeUint64(@{$regs}[0..3]);
            readingsBulkUpdate($hash, 'Enector_Status',        $status);
            readingsBulkUpdate($hash, 'Enector_Status_Text',   $KSEM_ENECTOR_STATUS{$status} // 'unknown');
            readingsBulkUpdate($hash, 'Enector_Current_L1',    sprintf('%.3f', KSEM_DecodeUint32(@{$regs}[12..13]) * 0.001));
            readingsBulkUpdate($hash, 'Enector_ChargePower',   sprintf('%.3f', KSEM_DecodeUint64(@{$regs}[40..43]) * 0.001));
            readingsBulkUpdate($hash, 'Enector_ChargedEnergy', sprintf('%.3f', KSEM_DecodeUint64(@{$regs}[48..51]) * 0.001));
        } else {
            Log3($name, 3, "$name: Modbus read failed (Enector, enableEnector set but no wallbox present?) - $errEn");
        }
    }

    # ── Monthly snapshot ──────────────────────────────────────────────────
    # Once per calendar month, freeze the current cumulative reading into
    # *_MonthEnd. DbLog then holds one data point per month per reading -
    # the dashboard just diffs consecutive MonthEnd values, exactly like the
    # old Excel's "Zaehlerstand" -> "Verbrauch" column did by hand.
    my $ym = strftime('%Y-%m', localtime());
    my $anchorYm = ReadingsVal($name, 'MonthAnchor_YM', '');
    if ($anchorYm eq '') {
        readingsBulkUpdate($hash, 'MonthAnchor_YM', $ym);
    } elsif ($anchorYm ne $ym) {
        readingsBulkUpdate($hash, 'Energy_Import_MonthEnd', sprintf('%.3f', $importKwh));
        readingsBulkUpdate($hash, 'Energy_Export_MonthEnd', sprintf('%.3f', $exportKwh));
        readingsBulkUpdate($hash, 'MonthAnchor_YM', $ym);
        Log3($name, 3, "$name: month rollover $anchorYm -> $ym, snapshot taken");
    }

    my $ts = strftime('%Y-%m-%d %H:%M:%S', localtime());
    readingsBulkUpdate($hash, 'lastUpdate', $ts);
    readingsEndUpdate($hash, 1);

    my $state = sprintf('Bezug: %.0f W (%.1f kWh gesamt) | Einspeisung: %.0f W (%.1f kWh gesamt)',
        $powerImport, $energyImportWh / 1000, $powerExport, $energyExportWh / 1000);
    readingsSingleUpdate($hash, 'state', $state, 1);

    Log3($name, 5, "$name: readings updated - $state");
    KSEM_ScheduleUpdate($hash);
    return;
}

1;

=pod
=item device
=item summary FHEM module for the Kostal Smart Energy Meter (local Modbus TCP)
=item summary_DE FHEM-Modul fuer den Kostal Smart Energy Meter (lokal per Modbus TCP)

=begin html

<a name="KSEM"></a>
<h3>KSEM</h3>

<p>Reads cumulative grid import/export energy and live power directly from a
<b>Kostal Smart Energy Meter</b> via local Modbus TCP. No cloud account, no
login, no extra CPAN modules beyond Perl core (IO::Socket::INET, IO::Select).</p>

<a name="KSEMdefine"></a>
<b>Define</b>
<ul>
  <code>define &lt;name&gt; KSEM &lt;ip&gt; [&lt;port&gt;]</code><br><br>
  <table>
    <tr><td><code>ip</code></td><td>IP address of the smart meter</td></tr>
    <tr><td><code>port</code></td><td>Modbus TCP port (default: 502)</td></tr>
  </table>
</ul>

<a name="KSEMset"></a>
<b>Set</b>
<ul>
  <li><code>update</code> &ndash; immediate data refresh</li>
</ul>

<a name="KSEMattr"></a>
<b>Attributes</b>
<ul>
  <li><code>interval</code> &ndash; poll interval in seconds (default: 60)</li>
  <li><code>timeout</code> &ndash; Modbus socket timeout in seconds (default: 3)</li>
  <li><code>disable</code> &ndash; disable all polling (1/0)</li>
  <li><code>disabledForIntervals</code> &ndash; pause polling in time ranges</li>
  <li><code>enablePlenticore</code> &ndash; also read Plenticore inverter/battery registers (1/0, default: 0). Only enable if a Plenticore is actually part of the local Kostal system - otherwise every cycle wastes a Modbus timeout on a register block that will never answer.</li>
  <li><code>enableEnector</code> &ndash; also read Enector wallbox registers (1/0, default: 0). Same caveat as <code>enablePlenticore</code> - only enable if a wallbox is actually present.</li>
</ul>

<a name="KSEMreadings"></a>
<b>Readings</b>
<ul>
  <li><code>Power_Import</code> &ndash; current grid draw (W, "Bezug")</li>
  <li><code>Power_Export</code> &ndash; current grid feed-in (W, "Einspeisung")</li>
  <li><code>Energy_Import_Total</code> &ndash; cumulative grid draw since meter install (kWh) - OBIS 1.8.0</li>
  <li><code>Energy_Export_Total</code> &ndash; cumulative grid feed-in since meter install (kWh) - OBIS 2.8.0</li>
  <li><code>Energy_Import_MonthEnd / Energy_Export_MonthEnd</code> &ndash; cumulative total snapshotted once per calendar month rollover, for monthly-delta reporting via DbLog</li>
  <li><code>MonthAnchor_YM</code> &ndash; internal, the year-month of the last snapshot (do not use for reporting)</li>
  <li><code>Power_Import_L1 / L2 / L3</code> &ndash; grid draw per phase (W)</li>
  <li><code>Power_Export_L1 / L2 / L3</code> &ndash; grid feed-in per phase (W)</li>
  <li><code>Current_L1 / L2 / L3</code> &ndash; current per phase (A)</li>
  <li><code>Voltage_L1 / L2 / L3</code> &ndash; voltage per phase (V)</li>
  <li><code>lastUpdate</code> &ndash; timestamp of last successful read</li>
  <li>only with <code>enablePlenticore=1</code>: <code>Plenticore_GridPowerTotal</code>, <code>Plenticore_InverterPowerAC</code>, <code>Plenticore_PVPowerDC</code>, <code>Plenticore_HomeConsumption</code>, <code>Plenticore_BatteryPower</code>, <code>Plenticore_BatterySoC</code>, <code>Plenticore_HomeConsumptionFromPV/Battery/Grid</code>, <code>Plenticore_ActiveChargeMode</code>, <code>Plenticore_WallboxChargePowerTotal/PV/Battery/Grid</code>, <code>Plenticore_InverterControlValue</code>, <code>Plenticore_CurtailmentActive</code> (all W unless noted, SoC in %)</li>
  <li>only with <code>enableEnector=1</code>: <code>Enector_Status</code> (numeric enum), <code>Enector_Status_Text</code>, <code>Enector_Current_L1</code> (A), <code>Enector_ChargePower</code> (W), <code>Enector_ChargedEnergy</code> (Wh)</li>
</ul>

=end html

=cut
