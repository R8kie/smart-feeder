// SmartFeeder — offline BLE companion app (Flutter, Dart 3)
// Single file, no external packages. Paste into DartPad or lib/main.dart.

import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter/material.dart';

void main() => runApp(const SmartFeederApp());

final messengerKey = GlobalKey<ScaffoldMessengerState>();
final app = AppState();
final bleLink = FeederBleLink();

class FeederBleLink {
  BluetoothDevice? _device;
  BluetoothCharacteristic? _statusChar;
  BluetoothCharacteristic? _scheduleChar;
  BluetoothCharacteristic? _commandChar;
  StreamSubscription<List<int>>? _statusSub;

  Future<void> sync(AppState state) async {
    await FlutterBluePlus.startScan(
      withServices: [Guid(FeederUuids.service)],
      timeout: const Duration(seconds: 6),
    );

    ScanResult? match;
    await for (final batch in FlutterBluePlus.scanResults) {
      if (batch.isNotEmpty) {
        match = batch.first;
        break;
      }
    }
    await FlutterBluePlus.stopScan();

    if (match == null) {
      state.update(() => state.bleConnected = false);
      state.say('Feeder-S3 не найдена рядом');
      return;
    }

    _device = match.device;
    await _device!.connect(timeout: const Duration(seconds: 8));
    final services = await _device!.discoverServices();

    for (final s in services) {
      if (s.uuid != Guid(FeederUuids.service)) continue;
      for (final c in s.characteristics) {
        if (c.uuid == Guid(FeederUuids.status)) _statusChar = c;
        if (c.uuid == Guid(FeederUuids.schedule)) _scheduleChar = c;
        if (c.uuid == Guid(FeederUuids.command)) _commandChar = c;
      }
    }

    if (_statusChar != null) {
      final raw = await _statusChar!.read();
      _applyStatusJson(raw, state);
      await _statusChar!.setNotifyValue(true);
      await _statusSub?.cancel();
      _statusSub = _statusChar!.onValueReceived
          .listen((bytes) => _applyStatusJson(bytes, state));
    }

    await sendCommand({
      'cmd': 'sync_time',
      'unixTs': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    });

    if (state.pendingSync && _scheduleChar != null) {
      final payload = jsonEncode({
        'configVersion': state.configVersion + 1,
        'updatedAt': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        'quietMode': false,
        'slots': [
          for (final f in state.feedings)
            {
              'id': f.id,
              'enabled': f.enabled,
              'hour': f.time.hour,
              'minute': f.time.minute,
              'days': 127,
              'grams': f.grams,
              'slowParts': 1,
              'slowPauseSec': 0,
              'skipIfLeftoverG': 30,
            },
        ],
      });
      await _scheduleChar!.write(utf8.encode(payload));
    }

    state.syncBle();
  }

  Future<void> sendCommand(Map<String, Object?> cmd) async {
    if (_commandChar == null) return;
    await _commandChar!.write(utf8.encode(jsonEncode(cmd)));
  }

  void _applyStatusJson(List<int> bytes, AppState state) {
    if (bytes.isEmpty) return;
    final map = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    state.update(() {
      state.bleConnected = true;
      state.lastSync = DateTime.now();
      state.configVersion =
          (map['configVersion'] as num?)?.toInt() ?? state.configVersion;
      state.bowlWeightG =
          (map['bowlWeightG'] as num?)?.toDouble() ?? state.bowlWeightG;
      state.vbatV = (map['vbatV'] as num?)?.toDouble() ?? state.vbatV;
      state.mainsConnected = (map['mains'] as bool?) ?? state.mainsConnected;
      state.tempC = (map['tempC'] as num?)?.toDouble() ?? state.tempC;
      state.humidityPct =
          (map['humidityPct'] as num?)?.toDouble() ?? state.humidityPct;
      state.camEvent = (map['camEvent'] as String?) ?? state.camEvent;
    });
  }
}


abstract final class FeederUuids {
  static const service = '8f4e0001-6c2a-4b9d-9e1f-3a7c5d200000';
  static const status = '8f4e0002-6c2a-4b9d-9e1f-3a7c5d200000';
  static const schedule = '8f4e0003-6c2a-4b9d-9e1f-3a7c5d200000';
  static const command = '8f4e0004-6c2a-4b9d-9e1f-3a7c5d200000';
  static const logs = '8f4e0005-6c2a-4b9d-9e1f-3a7c5d200000';
}

// ───────────────────────────── Helpers ─────────────────────────────

String two(int n) => n.toString().padLeft(2, '0');
String fmt(TimeOfDay t) => '${two(t.hour)}:${two(t.minute)}';
String fmtDt(DateTime d) => '${two(d.hour)}:${two(d.minute)}';

const months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];
const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String dateStr(DateTime d) => '${d.day} ${months[d.month - 1]} ${d.year}';

bool sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String untilText(Duration d) {
  final m = d.inMinutes;
  if (m < 1) return 'less than a minute';
  if (m < 60) return '$m min';
  return '${m ~/ 60} h ${m % 60} min';
}

// ───────────────────────────── Models ─────────────────────────────

enum FeedType {
  scheduled('Scheduled'),
  manual('Manual'),
  failed('Failed');

  const FeedType(this.label);
  final String label;
}

typedef FeedLog = ({
  DateTime at,
  FeedType type,
  int parts,
  int dispensed,
  int eaten,
  double mins,
});

class Feeding {
  Feeding({
    required this.id,
    required this.time,
    required this.grams,
    this.enabled = true,
  });
  final int id;
  TimeOfDay time;
  int grams;
  bool enabled;
  int get minutes => time.hour * 60 + time.minute;
}

enum AgeGroup {
  kitten('Kitten'),
  adult('Adult'),
  senior('Senior');

  const AgeGroup(this.label);
  final String label;
}

enum Activity {
  low('Low', 0.9),
  normal('Normal', 1.0),
  high('High', 1.15);

  const Activity(this.label, this.factor);
  final String label;
  final double factor;
}

// ───────────────────────────── Alerts ─────────────────────────────

enum Severity { info, warning, critical }

sealed class Alert {
  const Alert();
  String get id;
}

final class DeviceError extends Alert {
  const DeviceError(this.code, this.message);
  final String code, message;
  @override
  String get id => 'err-$code';
}

final class LowFood extends Alert {
  const LowFood(this.daysLeft, this.grams);
  final double daysLeft;
  final int grams;
  @override
  String get id => 'food';
}

final class CleaningDue extends Alert {
  const CleaningDue(this.daysSince);
  final int daysSince;
  @override
  String get id => 'clean';
}

final class FastEating extends Alert {
  const FastEating(this.gPerMin);
  final int gPerMin;
  @override
  String get id => 'fast';
}

final class BleOffline extends Alert {
  const BleOffline();
  @override
  String get id => 'ble';
}

final class LowBattery extends Alert {
  const LowBattery(this.vbatV);
  final double vbatV;
  @override
  String get id => 'batt';
}

typedef AlertInfo = ({
  String title,
  String detail,
  IconData icon,
  String? action,
  Severity level,
});

AlertInfo describe(Alert a) => switch (a) {
  DeviceError(:final code, :final message) => (
    title: 'Device error $code',
    detail: '$message. Check DRV8833 / mechanics or acknowledge.',
    icon: Icons.error_outline,
    action: 'Acknowledge',
    level: Severity.critical,
  ),
  LowFood(:final daysLeft, :final grams) => (
    title: 'Food running low',
    detail:
        'About ${daysLeft.toStringAsFixed(1)} days of food left ($grams g). Refill the hopper soon.',
    icon: Icons.inventory_2_outlined,
    action: 'Mark as refilled',
    level: Severity.warning,
  ),
  CleaningDue(:final daysSince) => (
    title: 'Time to clean the feeder',
    detail:
        'Last cleaned $daysSince days ago. Clean the bowl, hopper and dispenser.',
    icon: Icons.cleaning_services_outlined,
    action: 'Mark as cleaned',
    level: Severity.warning,
  ),
  FastEating(:final gPerMin) => (
    title: 'Your cat eats too fast',
    detail:
        'Eating speed is about $gPerMin g/min (limit ${AppState.fastThreshold}). Consider smaller portions or more frequent meals.',
    icon: Icons.speed,
    action: 'Dismiss',
    level: Severity.info,
  ),
  BleOffline() => (
    title: 'BLE out of range (offline cache)',
    detail: 'Schedules run autonomously on ESP32-S3 via RTC. Sync over BLE when nearby.',
    icon: Icons.bluetooth_disabled_rounded,
    action: 'Sync BLE',
    level: Severity.info,
  ),
  LowBattery(:final vbatV) => (
    title: vbatV < 6.8
        ? 'Critical 2S battery (${vbatV.toStringAsFixed(2)} V)'
        : 'Low 2S battery (${vbatV.toStringAsFixed(2)} V)',
    detail: vbatV < 6.8
        ? 'Below 6.8 V: ESP32-S3 enters deep sleep.'
        : 'Below 7.0 V: motors are locked to protect the 2S pack.',
    icon: Icons.battery_alert,
    action: null,
    level: vbatV < 6.8 ? Severity.critical : Severity.warning,
  ),
};

// ───────────────────────────── State ─────────────────────────────

class AppState extends ChangeNotifier {
  AppState() {
    _seed();
    _ticker = Timer.periodic(const Duration(seconds: 20), (_) => _tick());
  }

  Timer? _ticker;
  static const fastThreshold = 25;
  static const hopperCapacity = 1000;

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  DateTime get now => DateTime.now();

  // ── cat
  String catName = 'Misty';
  double weightKg = 4.5;
  AgeGroup age = AgeGroup.adult;
  bool neutered = true;
  Activity activity = Activity.normal;
  int kcalPer100 = 350;

  // ── schedule
  int _nextId = 1;
  final List<Feeding> feedings = [];
  final Set<String> _ran = {};
  bool pendingSync = false;
  int configVersion = 12;

  // ── logs
  final List<FeedLog> logs = [];

  // ── eating speed
  int? fastSpeed;
  bool catEatsFast = false;

  // ── hardware (ESP32-S3 + MCP23017 + DRV8833 + HX711 + DHT22 + U9 Cam)
  int hopperGrams = 1000;
  double bowlWeightG = 14.0;
  double vbatV = 7.84;
  bool mainsConnected = true;
  double tempC = 23.4;
  double humidityPct = 38.0;
  String camEvent = 'cat_detected';

  late DateTime lastCleaned = now.subtract(const Duration(days: 8));
  int cleanEveryDays = 7;
  List<({String code, String message})> errors = [];
  bool bleConnected = true;
  DateTime lastSync = DateTime.now();
  bool soundOn = true;
  int volume = 80;
  int brightness = 70;
  bool pushAlerts = true;
  ThemeMode themeMode = ThemeMode.system;

  bool get motorsLocked => vbatV < 7.0;
  bool get camPowered => mainsConnected && vbatV >= 7.0;
  int get batteryPercent =>
      (((vbatV - 6.6) / (8.4 - 6.6)) * 100).round().clamp(0, 100).toInt();

  void _seed() {
    void add(int h, int m, int g) => feedings.add(
      Feeding(
        id: _nextId++,
        time: TimeOfDay(hour: h, minute: m),
        grams: g,
      ),
    );
    add(8, 0, 25);
    add(13, 0, 25);
    add(19, 0, 25);

    final n = now;
    final nm = n.hour * 60 + n.minute;
    for (final f in feedings) {
      if (f.minutes <= nm) {
        final eaten = (f.grams * 0.95).round();
        logs.add((
          at: DateTime(n.year, n.month, n.day, f.time.hour, f.time.minute),
          type: FeedType.scheduled,
          parts: 1,
          dispensed: f.grams,
          eaten: eaten,
          mins: eaten / 12,
        ));
        _ran.add(_key(f, n));
      }
    }

    for (var d = 1; d <= 30; d++) {
      final day = DateTime(n.year, n.month, n.day - d);
      for (final f in feedings) {
        final eaten = f.grams - ((d * 7 + f.id * 3) % 4);
        logs.add((
          at: DateTime(
            day.year,
            day.month,
            day.day,
            f.time.hour,
            f.time.minute,
          ),
          type: FeedType.scheduled,
          parts: 1,
          dispensed: f.grams,
          eaten: eaten,
          mins: eaten / (10 + (d + f.id) % 5),
        ));
      }
    }
  }

  String _key(Feeding f, DateTime d) => '${f.id}-${d.year}-${d.month}-${d.day}';

  void _tick() {
    final n = now;
    final nm = n.hour * 60 + n.minute;
    for (final f in feedings) {
      if (!f.enabled) continue;
      final k = _key(f, n);
      if (f.minutes <= nm && nm - f.minutes < 5 && !_ran.contains(k)) {
        _ran.add(k);
        say(runFeeding(f.grams, FeedType.scheduled));
      }
    }
    notifyListeners();
  }

  void say(String msg) {
    final m = messengerKey.currentState;
    if (m == null) return;
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(content: Text(msg)));
  }

  void mutate(void Function() change) {
    final before = alerts.map((a) => a.id).toSet();
    change();
    notifyListeners();
    if (pushAlerts) {
      for (final a in alerts) {
        if (!before.contains(a.id)) say('⚠ ${describe(a).title}');
      }
    }
  }

  void update(void Function() change) => mutate(change);

  void syncBle() => mutate(() {
    bleConnected = true;
    lastSync = now;
    if (pendingSync) {
      configVersion++;
      pendingSync = false;
    }
  });

  // ── schedule
  int get scheduledGrams =>
      feedings.where((f) => f.enabled).fold(0, (s, f) => s + f.grams);

  void saveFeeding(Feeding? existing, TimeOfDay t, int grams) => mutate(() {
    if (existing == null) {
      feedings.add(Feeding(id: _nextId++, time: t, grams: grams));
    } else {
      existing.time = t;
      existing.grams = grams;
    }
    feedings.sort((a, b) => a.minutes.compareTo(b.minutes));
    if (bleConnected) {
      configVersion++;
      pendingSync = false;
    } else {
      pendingSync = true;
    }
  });
  void removeFeeding(int id) => mutate(() {
    feedings.removeWhere((f) => f.id == id);
    if (bleConnected) {
      configVersion++;
      pendingSync = false;
    } else {
      pendingSync = true;
    }
  });
  ({Feeding feeding, DateTime at})? get nextFeeding {
    final n = now;
    ({Feeding feeding, DateTime at})? best;
    for (final f in feedings) {
      if (!f.enabled) continue;
      var t = DateTime(n.year, n.month, n.day, f.time.hour, f.time.minute);
      if (!t.isAfter(n)) t = t.add(const Duration(days: 1));
      if (best == null || t.isBefore(best.at)) best = (feeding: f, at: t);
    }
    return best;
  }

  // ── today
  List<FeedLog> get todayLogs {
    final n = now;
    final list = logs.where((l) => sameDay(l.at, n)).toList();
    list.sort((a, b) => b.at.compareTo(a.at));
    return list;
  }

  int get todayDispensed => todayLogs.fold(0, (s, l) => s + l.dispensed);
  int get todayEaten => todayLogs.fold(0, (s, l) => s + max(0, l.eaten));
  int get todayTarget => scheduledGrams;
  // ── cat → portion
  double get dailyKcal {
    final rer = (70 * pow(weightKg, 0.75)).toDouble();
    final lifeStage = switch ((age, neutered)) {
      (AgeGroup.kitten, _) => 2.5,
      (AgeGroup.senior, _) => 1.1,
      (AgeGroup.adult, true) => 1.2,
      (AgeGroup.adult, false) => 1.4,
    };
    return rer * lifeStage * activity.factor;
  }

  int get recommendedGrams => (dailyKcal / kcalPer100 * 100).round();
  void applyRecommendation() {
    final active = feedings.where((f) => f.enabled).toList();
    if (active.isEmpty) return;
    final per = max(5, ((recommendedGrams / active.length) / 5).round() * 5);
    mutate(() {
      for (final f in active) {
        f.grams = per;
      }
      pendingSync = !bleConnected;
      if (bleConnected) configVersion++;
    });
  }

  // ── food / alerts
  double? get daysOfFood =>
      scheduledGrams == 0 ? null : hopperGrams / scheduledGrams;
  List<Alert> get alerts {
    final out = <Alert>[for (final e in errors) DeviceError(e.code, e.message)];
    final d = daysOfFood;
    if (d != null && d < 2) out.add(LowFood(d, hopperGrams));
    final since = now.difference(lastCleaned).inDays;
    if (since >= cleanEveryDays) out.add(CleaningDue(since));
    if (fastSpeed case final s?) out.add(FastEating(s));
    if (!bleConnected) out.add(const BleOffline());
    if (vbatV < 7.0) out.add(LowBattery(vbatV));
    return out;
  }

  void runAction(Alert a) => mutate(() {
    switch (a) {
      case DeviceError(:final code):
        errors.removeWhere((e) => e.code == code);
      case LowFood():
        hopperGrams = hopperCapacity;
      case CleaningDue():
        lastCleaned = now;
      case FastEating():
        fastSpeed = null;
      case BleOffline():
        syncBle();
      case LowBattery():
        break;
    }
  });
  void addError(String code, String message) => mutate(() {
    if (!errors.any((e) => e.code == code)) {
      errors.add((code: code, message: message));
    }
  });
  void resetDemo() => mutate(() {
    errors.clear();
    hopperGrams = hopperCapacity;
    lastCleaned = now;
    vbatV = 7.84;
    mainsConnected = true;
    bleConnected = true;
    pendingSync = false;
    fastSpeed = null;
    catEatsFast = false;
    camEvent = 'cat_detected';
  });
  // ── feeding + HX711 bowl scale simulation
  String runFeeding(int grams, FeedType type) {
    var msg = '';
    mutate(() {
      final at = now;
      FeedLog failed() => (
        at: at,
        type: FeedType.failed,
        parts: 1,
        dispensed: 0,
        eaten: 0,
        mins: 0.0,
      );
      if (motorsLocked) {
        logs.add(failed());
        msg = 'Feeding blocked: VBAT < 7.0 V';
        return;
      }
      if (errors.any((e) => e.code == 'E01')) {
        logs.add(failed());
        msg = 'Feeding failed: motor jammed';
        return;
      }
      if (hopperGrams < grams) {
        if (!errors.any((e) => e.code == 'E04')) {
          errors.add((
            code: 'E04',
            message: 'Hopper empty, nothing to dispense',
          ));
        }
        logs.add(failed());
        msg = 'Feeding failed: hopper empty';
        return;
      }
      hopperGrams -= grams;
      bowlWeightG += grams;

      final row = (
        at: at,
        type: type,
        parts: 1,
        dispensed: grams,
        eaten: -1,
        mins: 0.0,
      );
      logs.add(row);
      msg = 'Dispensing $grams g…';
      Timer(const Duration(seconds: 4), () => _finishEating(row));
    });
    return msg;
  }

  void _finishEating(FeedLog row) => mutate(() {
    final i = logs.indexOf(row);
    if (i < 0) return;
    final eaten = catEatsFast ? row.dispensed : (row.dispensed * 0.95).round();
    bowlWeightG = max(0.0, bowlWeightG - eaten);
    final speed = catEatsFast ? 40.0 : 12.0;
    logs[i] = (
      at: row.at,
      type: row.type,
      parts: row.parts,
      dispensed: row.dispensed,
      eaten: eaten,
      mins: eaten / speed,
    );
    fastSpeed = speed > fastThreshold ? speed.round() : null;
  });
  ({int dispensed, int eaten}) dayStat(DateTime d) {
    final day = logs.where((l) => sameDay(l.at, d)).toList();
    if (day.isNotEmpty) {
      return (
        dispensed: day.fold(0, (s, l) => s + l.dispensed),
        eaten: day.fold(0, (s, l) => s + max(0, l.eaten)),
      );
    }
    final n = now;
    final today = DateTime(n.year, n.month, n.day);
    final dd = DateTime(d.year, d.month, d.day);
    if (dd.isBefore(today)) {
      final k = today.difference(dd).inDays;
      return (dispensed: 75, eaten: 75 - (k * 37) % 9);
    }
    return (dispensed: 0, eaten: 0);
  }
}

// ───────────────────────────── App ─────────────────────────────
class SmartFeederApp extends StatelessWidget {
  const SmartFeederApp({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) => MaterialApp(
        title: 'SmartFeeder',
        debugShowCheckedModeBanner: false,
        scaffoldMessengerKey: messengerKey,
        themeMode: app.themeMode,
        theme: ThemeData(
          useMaterial3: true,
          colorScheme:
              ColorScheme.fromSeed(
                seedColor: const Color(0xFFB57EDC),
                brightness: Brightness.light,
              ).copyWith(
                primary: const Color(0xFF9B5DE5),
                secondary: const Color(0xFFF06BAA),
                primaryContainer: const Color(0xFFEBD8FF),
              ),
          scaffoldBackgroundColor: const Color(0xFFFBF3FC),
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 50),
              shape: const StadiumBorder(),
            ),
          ),
          outlinedButtonTheme: OutlinedButtonThemeData(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              shape: const StadiumBorder(),
            ),
          ),
        ),
        darkTheme: ThemeData(
          useMaterial3: true,
          colorScheme:
              ColorScheme.fromSeed(
                seedColor: const Color(0xFFB57EDC),
                brightness: Brightness.dark,
              ).copyWith(
                primary: const Color(0xFFD7B3FF),
                secondary: const Color(0xFFFF8FC4),
                primaryContainer: const Color(0xFF4A2D6B),
              ),
          scaffoldBackgroundColor: const Color(0xFF0F0A12),
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 50),
              shape: const StadiumBorder(),
            ),
          ),
          outlinedButtonTheme: OutlinedButtonThemeData(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              shape: const StadiumBorder(),
            ),
          ),
        ),
        home: const RootShell(),
      ),
    );
  }
}

void openAlerts(BuildContext context) =>
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const AlertsPage()));

class OneUiBackButton extends StatelessWidget {
  const OneUiBackButton({super.key, this.onPressed});
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed ?? () => Navigator.of(context).maybePop(),
      style: TextButton.styleFrom(
        minimumSize: const Size(36, 36),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        shape: const StadiumBorder(),
      ),
      icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 14),
      label: const Text('Back', style: TextStyle(fontSize: 13)),
    );
  }
}

class RootShell extends StatefulWidget {
  const RootShell({super.key});
  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  int tab = 0;
  static const titles = [
    'SmartFeeder',
    'Schedule',
    'History',
    'Cat & Portion',
    'Device',
  ];
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final n = app.alerts.length;
        return PopScope(
          canPop: tab == 0,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && tab != 0) {
              setState(() => tab = 0);
            }
          },
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Scaffold(
                body: SafeArea(
                  bottom: false,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 8, 8),
                        child: Row(
                          children: [
                            if (tab != 0)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: OneUiBackButton(
                                  onPressed: () => setState(() => tab = 0),
                                ),
                              ),
                            Expanded(
                              child: Text(
                                titles[tab],
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Alerts',
                              onPressed: () => openAlerts(context),
                              icon: Badge(
                                isLabelVisible: n > 0,
                                label: Text('$n'),
                                child: const Icon(Icons.notifications_outlined),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: switch (tab) {
                          0 => const HomePage(),
                          1 => const SchedulePage(),
                          2 => const HistoryPage(),
                          3 => const CatPage(),
                          _ => const DevicePage(),
                        },
                      ),
                    ],
                  ),
                ),
                bottomNavigationBar: NavigationBar(
                  selectedIndex: tab,
                  onDestinationSelected: (i) => setState(() => tab = i),
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.home_outlined),
                      selectedIcon: Icon(Icons.home),
                      label: 'Home',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.schedule_outlined),
                      selectedIcon: Icon(Icons.schedule),
                      label: 'Schedule',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.history),
                      selectedIcon: Icon(Icons.history_toggle_off),
                      label: 'History',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.pets_outlined),
                      selectedIcon: Icon(Icons.pets),
                      label: 'Cat',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.settings_outlined),
                      selectedIcon: Icon(Icons.settings),
                      label: 'Device',
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ───────────────────────────── Shared widgets ─────────────────────────────
class OneCard extends StatelessWidget {
  const OneCard({
    super.key,
    required this.child,
    this.color,
    this.margin,
    this.shape,
  });
  final Widget child;
  final Color? color;
  final EdgeInsetsGeometry? margin;
  final ShapeBorder? shape;
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: margin ?? const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: color ?? (dark ? const Color(0xFF21172A) : Colors.white),
        shape:
            shape ??
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

class AlertCard extends StatelessWidget {
  const AlertCard(this.alert, {super.key, this.compact = false});
  final Alert alert;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final info = describe(alert);
    final cs = Theme.of(context).colorScheme;
    final color = switch (info.level) {
      Severity.critical => cs.error,
      Severity.warning => Colors.amber,
      Severity.info => cs.primary,
    };
    return OneCard(
      color: color.withAlpha(36),
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: color.withAlpha(120)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: compact ? () => openAlerts(context) : null,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(info.icon, color: color),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          info.title,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        if (!compact) ...[
                          const SizedBox(height: 4),
                          Text(info.detail),
                        ],
                      ],
                    ),
                  ),
                  if (compact) const Icon(Icons.chevron_right),
                ],
              ),
              if (!compact && info.action != null)
                Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: FilledButton.tonal(
                      onPressed: () => app.runAction(alert),
                      child: Text(info.action!),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ───────────────────────────── Home ─────────────────────────────
class HomePage extends StatelessWidget {
  const HomePage({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final tt = Theme.of(context).textTheme;
        final next = app.nextFeeding;
        final target = app.todayTarget;
        final eaten = app.todayEaten;
        final pct = target == 0
            ? 0.0
            : (eaten / target).clamp(0.0, 1.0).toDouble();
        final logs = app.todayLogs;
        final n = app.now;
        final nm = n.hour * 60 + n.minute;
        final upcoming = app.feedings
            .where((f) => f.enabled && f.minutes > nm)
            .toList();
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            for (final a in app.alerts.take(2)) AlertCard(a, compact: true),
            OneCard(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Next feeding for ${app.catName}',
                            style: tt.labelLarge,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            next == null
                                ? '—'
                                : '${fmtDt(next.at)}${sameDay(next.at, n) ? '' : ' tomorrow'}',
                            style: tt.displaySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            next == null
                                ? 'No feeding scheduled'
                                : 'in ${untilText(next.at.difference(n))} · ${next.feeding.grams} g',
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.restaurant, size: 44, color: cs.primary),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            OneCard(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Row(
                  children: [
                    SizedBox(
                      width: 84,
                      height: 84,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          SizedBox.expand(
                            child: CircularProgressIndicator(
                              value: pct,
                              strokeWidth: 9,
                            ),
                          ),
                          Text(
                            '${(pct * 100).round()}%',
                            style: tt.titleMedium,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 20),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Eaten today', style: tt.labelLarge),
                          Text('$eaten g of $target g', style: tt.titleLarge),
                          const SizedBox(height: 4),
                          Text(
                            'Dispensed: ${app.todayDispensed} g',
                            style: tt.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(54),
              ),
              onPressed: () => showFeedNowSheet(context),
              icon: const Icon(Icons.restaurant_menu),
              label: const Text('Feed now'),
            ),
            const SectionTitle('Today'),
            OneCard(
              child: Column(
                children: [
                  if (logs.isEmpty && upcoming.isEmpty)
                    const ListTile(title: Text('No feedings yet')),
                  for (final l in logs) FeedLogTile(l),
                  for (final f in upcoming)
                    ListTile(
                      leading: const Icon(Icons.schedule),
                      title: Text('${fmt(f.time)} · Scheduled'),
                      subtitle: Text('${f.grams} g planned'),
                      trailing: const Text('Upcoming'),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class FeedLogTile extends StatelessWidget {
  const FeedLogTile(this.log, {super.key});
  final FeedLog log;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final failed = log.type == FeedType.failed;
    final pending = log.eaten < 0;
    final title =
        '${fmtDt(log.at)} · ${log.type.label}'
        '${log.parts > 1 ? ' ×${log.parts}' : ''}';
    final subtitle = failed
        ? 'Food was not dispensed'
        : pending
        ? 'Given ${log.dispensed} g · cat is eating…'
        : 'Given ${log.dispensed} g · ate ${log.eaten} g in ${log.mins.toStringAsFixed(1)} min';
    return ListTile(
      leading: Icon(
        failed
            ? Icons.error_outline
            : pending
            ? Icons.hourglass_top
            : Icons.check_circle_outline,
        color: failed
            ? cs.error
            : pending
            ? cs.onSurfaceVariant
            : Colors.green,
      ),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: failed || pending || log.dispensed == 0
          ? null
          : Text('${(log.eaten / log.dispensed * 100).round()}%'),
    );
  }
}

void showFeedNowSheet(BuildContext context) {
  var grams = 25;
  showModalBottomSheet(
    context: context,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                OneUiBackButton(onPressed: () => Navigator.pop(ctx)),
                Expanded(
                  child: Text(
                    'Manual feeding',
                    textAlign: TextAlign.center,
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(width: 72),
              ],
            ),
            const SizedBox(height: 8),
            Text('$grams g', style: Theme.of(ctx).textTheme.displaySmall),
            Slider(
              value: grams.toDouble(),
              min: 5,
              max: 100,
              divisions: 19,
              label: '$grams g',
              onChanged: (v) => setS(() => grams = v.round()),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
              ),
              onPressed: () {
                Navigator.pop(ctx);
                app.say(app.runFeeding(grams, FeedType.manual));
              },
              icon: const Icon(Icons.restaurant_menu),
              label: const Text('Feed now'),
            ),
          ],
        ),
      ),
    ),
  );
}

// ───────────────────────────── Schedule ─────────────────────────────
class ReminderHeader extends StatelessWidget {
  const ReminderHeader(this.text, {super.key, this.trailing});
  final String text;
  final String? trailing;
  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
      child: Row(
        children: [
          Text(
            text,
            style: tt.titleSmall?.copyWith(
              color: cs.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const Spacer(),
          if (trailing != null) Text(trailing!, style: tt.bodySmall),
        ],
      ),
    );
  }
}

class RoundCheck extends StatelessWidget {
  const RoundCheck({super.key, required this.done});
  final bool done;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: done ? cs.primary : null,
        border: done ? null : Border.all(color: cs.outline, width: 2),
      ),
      child: done ? Icon(Icons.check, size: 17, color: cs.onPrimary) : null,
    );
  }
}

class SchedulePage extends StatelessWidget {
  const SchedulePage({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final tt = Theme.of(context).textTheme;
        final cs = Theme.of(context).colorScheme;
        final dark = Theme.of(context).brightness == Brightness.dark;
        final n = app.now;
        final nm = n.hour * 60 + n.minute;
        final upcoming = app.feedings
            .where((f) => f.enabled && f.minutes > nm)
            .toList();
        final done = app.feedings
            .where((f) => f.enabled && f.minutes <= nm)
            .toList();
        final off = app.feedings.where((f) => !f.enabled).toList();
        final rec = app.recommendedGrams;
        final diff = app.scheduledGrams - rec;
        final ok = diff.abs() <= rec * 0.1;
        Widget row(Feeding f, {required bool completed}) => Dismissible(
          key: ValueKey(f.id),
          direction: DismissDirection.endToStart,
          background: Container(
            color: cs.error,
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 24),
            child: const Icon(Icons.delete_outline),
          ),
          onDismissed: (_) {
            app.removeFeeding(f.id);
            app.say('Reminder deleted');
          },
          child: ListTile(
            onTap: () => showFeedingEditor(context, existing: f),
            contentPadding: const EdgeInsets.only(left: 16, right: 4),
            leading: RoundCheck(done: completed),
            title: Text(
              'Feed ${f.grams} g',
              style: tt.titleMedium?.copyWith(
                color: f.enabled && !completed ? null : cs.outline,
              ),
            ),
            subtitle: Row(
              children: [
                Icon(Icons.alarm, size: 14, color: cs.primary),
                const SizedBox(width: 4),
                Text('${fmt(f.time)} · Every day'),
              ],
            ),
            trailing: IconButton(
              tooltip: f.enabled ? 'Alarm on' : 'Alarm off',
              icon: Icon(
                f.enabled
                    ? Icons.notifications_active_outlined
                    : Icons.notifications_off_outlined,
              ),
              onPressed: () => app.update(() {
                f.enabled = !f.enabled;
                app.pendingSync = !app.bleConnected;
              }),
            ),
          ),
        );
        Widget group(
          String title,
          List<Feeding> items, {
          bool completed = false,
        }) {
          if (items.isEmpty) return const SizedBox.shrink();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ReminderHeader(title, trailing: '${items.length}'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: OneCard(
                  child: Column(
                    children: [
                      for (var i = 0; i < items.length; i++) ...[
                        if (i > 0) const Divider(height: 1, indent: 58),
                        row(items[i], completed: completed),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          );
        }

        return Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 8),
                children: [
                  if (app.pendingSync)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: OneCard(
                        color: cs.primary.withAlpha(32),
                        child: ListTile(
                          leading: Icon(Icons.sync_rounded, color: cs.primary),
                          title: const Text('Unsynced schedule changes'),
                          trailing: TextButton(
                            onPressed: () async {
                              await bleLink.sync(app);
                              app.say(
                                'Synced to ESP32-S3 (#${app.configVersion})',
                              );
                            },
                            child: const Text('Sync'),
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: OneCard(
                      child: ListTile(
                        leading: Icon(
                          ok ? Icons.check_circle_outline : Icons.info_outline,
                          color: ok ? Colors.green : Colors.amber,
                        ),
                        title: Text('${app.scheduledGrams} g per day'),
                        subtitle: Text(
                          ok
                              ? 'Matches the recommended $rec g for ${app.catName}'
                              : '${diff > 0 ? 'Over' : 'Under'} the recommended $rec g by ${diff.abs()} g',
                        ),
                      ),
                    ),
                  ),
                  if (app.feedings.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: Text('No reminders yet')),
                    ),
                  group('Today', upcoming),
                  group('Completed', done, completed: true),
                  group('Alarm off', off),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Material(
                color: dark ? const Color(0xFF2D2038) : Colors.white,
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => showFeedingEditor(context),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 15,
                    ),
                    child: Row(
                      children: [
                        Text(
                          'Add reminder',
                          style: TextStyle(color: cs.outline),
                        ),
                        const Spacer(),
                        Icon(Icons.add_circle, color: cs.primary),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

void showFeedingEditor(BuildContext context, {Feeding? existing}) {
  var time = existing?.time ?? const TimeOfDay(hour: 12, minute: 0);
  var grams = existing?.grams ?? 25;
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                OneUiBackButton(onPressed: () => Navigator.pop(ctx)),
                Expanded(
                  child: Text(
                    existing == null ? 'Add feeding' : 'Edit feeding',
                    textAlign: TextAlign.center,
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(width: 72),
              ],
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
              ),
              onPressed: () async {
                final t = await showTimePicker(context: ctx, initialTime: time);
                if (t != null) setS(() => time = t);
              },
              icon: const Icon(Icons.schedule),
              label: Text(
                fmt(time),
                style: Theme.of(ctx).textTheme.headlineSmall,
              ),
            ),
            const SizedBox(height: 16),
            Text('Portion: $grams g'),
            Slider(
              value: grams.toDouble(),
              min: 5,
              max: 200,
              divisions: 39,
              label: '$grams g',
              onChanged: (v) => setS(() => grams = v.round()),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                if (existing != null)
                  TextButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      app.removeFeeding(existing.id);
                    },
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Delete'),
                  ),
                const Spacer(),
                FilledButton(
                  onPressed: () {
                    app.saveFeeding(existing, time, grams);
                    Navigator.pop(ctx);
                  },
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

// ───────────────────────────── History + statistics ─────────────────────────────
typedef StatRow = ({String label, String short, int dispensed, int eaten});
String dayLabel(DateTime d) {
  final n = app.now;
  final today = DateTime(n.year, n.month, n.day);
  final diff = today.difference(DateTime(d.year, d.month, d.day)).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  return '${weekdays[d.weekday - 1]}, ${d.day} ${months[d.month - 1]}';
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});
  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  int period = 0;
  List<StatRow> _rows() {
    final n = app.now;
    final today = DateTime(n.year, n.month, n.day);
    StatRow day(int i) {
      final d = DateTime(today.year, today.month, today.day - i);
      final s = app.dayStat(d);
      return (
        label: dayLabel(d),
        short: weekdays[d.weekday - 1].substring(0, 1),
        dispensed: s.dispensed,
        eaten: s.eaten,
      );
    }

    StatRow month(int k) {
      final first = DateTime(today.year, today.month - k, 1);
      final count = DateTime(first.year, first.month + 1, 0).day;
      var disp = 0, eat = 0;
      for (var d = 1; d <= count; d++) {
        final s = app.dayStat(DateTime(first.year, first.month, d));
        disp += s.dispensed;
        eat += s.eaten;
      }
      return (
        label: '${months[first.month - 1]} ${first.year}',
        short: months[first.month - 1].substring(0, 1),
        dispensed: disp,
        eaten: eat,
      );
    }

    return switch (period) {
      0 => [for (var i = 0; i < 7; i++) day(i)],
      1 => [for (var i = 0; i < 30; i++) day(i)],
      _ => [for (var k = 0; k < 12; k++) month(k)],
    };
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final tt = Theme.of(context).textTheme;
        final rows = _rows();
        final chart = rows.reversed.toList();
        final maxV = rows.fold(1, (m, r) => max(m, r.dispensed));
        final totalEaten = rows.fold(0, (s, r) => s + r.eaten);
        final totalGiven = rows.fold(0, (s, r) => s + r.dispensed);
        final active = rows.where((r) => r.eaten > 0).length;
        final avg = active == 0 ? 0 : (totalEaten / active).round();
        final rate = totalGiven == 0
            ? 0
            : (totalEaten / totalGiven * 100).round();
        final unit = period == 2 ? 'month' : 'day';
        final n = app.now;
        final from = DateTime(n.year, n.month, n.day - (period == 0 ? 6 : 29));
        final inRange = app.logs.where((l) => !l.at.isBefore(from)).toList();
        inRange.sort((a, b) => b.at.compareTo(a.at));
        final list = <Widget>[];
        var idx = 0;
        while (idx < inRange.length) {
          final day = inRange[idx].at;
          final items = <Widget>[];
          while (idx < inRange.length && sameDay(inRange[idx].at, day)) {
            if (items.isNotEmpty) {
              items.add(const Divider(height: 1, indent: 56));
            }
            items.add(FeedLogTile(inRange[idx]));
            idx++;
          }
          final st = app.dayStat(day);
          list.add(
            ReminderHeader(
              dayLabel(day),
              trailing: 'ate ${st.eaten} / ${st.dispensed} g',
            ),
          );
          list.add(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: OneCard(child: Column(children: items)),
            ),
          );
        }
        Widget stat(String value, String label) => Expanded(
          child: Column(
            children: [
              Text(
                value,
                style: tt.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
              Text(label, style: tt.labelSmall, textAlign: TextAlign.center),
            ],
          ),
        );
        const names = ['Week', 'Month', 'Year'];
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                children: [
                  for (var i = 0; i < names.length; i++)
                    ChoiceChip(
                      label: Text(names[i]),
                      selected: period == i,
                      onSelected: (_) => setState(() => period = i),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
              child: Row(
                children: [
                  stat('$avg g', 'avg eaten / $unit'),
                  stat('$totalEaten g', 'total eaten'),
                  stat('$rate%', 'eaten vs given'),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 120,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (final r in chart)
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: chart.length > 14 ? 0.5 : 3,
                              ),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  FractionallySizedBox(
                                    alignment: Alignment.bottomCenter,
                                    heightFactor: max(0.02, r.dispensed / maxV),
                                    child: Container(
                                      color: cs.primary.withAlpha(60),
                                    ),
                                  ),
                                  FractionallySizedBox(
                                    alignment: Alignment.bottomCenter,
                                    heightFactor: max(0.0, r.eaten / maxV),
                                    child: Container(color: cs.primary),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (period == 0)
                    Row(
                      children: [
                        for (final r in chart)
                          Expanded(
                            child: Center(
                              child: Text(r.short, style: tt.labelSmall),
                            ),
                          ),
                      ],
                    )
                  else
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(chart.first.label, style: tt.labelSmall),
                        Text(chart.last.label, style: tt.labelSmall),
                      ],
                    ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Container(width: 10, height: 10, color: cs.primary),
                      const SizedBox(width: 6),
                      Text('Eaten', style: tt.labelSmall),
                      const SizedBox(width: 14),
                      Container(
                        width: 10,
                        height: 10,
                        color: cs.primary.withAlpha(60),
                      ),
                      const SizedBox(width: 6),
                      Text('Given', style: tt.labelSmall),
                    ],
                  ),
                ],
              ),
            ),
            if (period == 2) ...[
              const ReminderHeader('By month'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: OneCard(
                  child: Column(
                    children: [
                      for (final r in rows)
                        ListTile(
                          leading: const Icon(Icons.calendar_month_outlined),
                          title: Text(r.label),
                          subtitle: Text('Given ${r.dispensed} g'),
                          trailing: Text('ate ${r.eaten} g'),
                        ),
                    ],
                  ),
                ),
              ),
            ] else
              ...list,
          ],
        );
      },
    );
  }
}

// ───────────────────────────── Cat & portion ─────────────────────────────
class CatPage extends StatelessWidget {
  const CatPage({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final tt = Theme.of(context).textTheme;
        final cs = Theme.of(context).colorScheme;
        final rec = app.recommendedGrams;
        final diff = app.scheduledGrams - rec;
        final ok = diff.abs() <= rec * 0.1;
        final meals = app.feedings.where((f) => f.enabled).length;
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            OneCard(
              color: cs.primaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Recommended for ${app.catName}',
                      style: tt.labelLarge,
                    ),
                    Text(
                      '$rec g / day',
                      style: tt.displaySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '${app.dailyKcal.round()} kcal'
                      '${meals == 0 ? '' : ' · ≈ ${(rec / meals).round()} g × $meals meals'}',
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(
                          ok ? Icons.check_circle : Icons.info_outline,
                          size: 18,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            ok
                                ? 'Your schedule (${app.scheduledGrams} g) matches'
                                : 'Schedule is ${app.scheduledGrams} g: ${diff > 0 ? 'over' : 'under'} by ${diff.abs()} g',
                          ),
                        ),
                      ],
                    ),
                    if (!ok) ...[
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: () {
                          app.applyRecommendation();
                          app.say('Schedule updated to ~$rec g/day');
                        },
                        child: const Text('Apply to schedule'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SectionTitle('Profile'),
            OneCard(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFormField(
                      initialValue: app.catName,
                      decoration: const InputDecoration(
                        labelText: 'Name',
                        prefixIcon: Icon(Icons.pets),
                      ),
                      onChanged: (v) =>
                          app.update(() => app.catName = v.isEmpty ? 'Cat' : v),
                    ),
                    const SizedBox(height: 16),
                    Text('Weight: ${app.weightKg.toStringAsFixed(1)} kg'),
                    Slider(
                      value: app.weightKg,
                      min: 1,
                      max: 10,
                      divisions: 18,
                      label: '${app.weightKg.toStringAsFixed(1)} kg',
                      onChanged: (v) => app.update(() => app.weightKg = v),
                    ),
                    const Text('Age'),
                    const SizedBox(height: 6),
                    SegmentedButton<AgeGroup>(
                      segments: [
                        for (final a in AgeGroup.values)
                          ButtonSegment(value: a, label: Text(a.label)),
                      ],
                      selected: {app.age},
                      onSelectionChanged: (s) =>
                          app.update(() => app.age = s.first),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Neutered / spayed'),
                      value: app.neutered,
                      onChanged: (v) => app.update(() => app.neutered = v),
                    ),
                    const Text('Activity'),
                    const SizedBox(height: 6),
                    SegmentedButton<Activity>(
                      segments: [
                        for (final a in Activity.values)
                          ButtonSegment(value: a, label: Text(a.label)),
                      ],
                      selected: {app.activity},
                      onSelectionChanged: (s) =>
                          app.update(() => app.activity = s.first),
                    ),
                    const SizedBox(height: 16),
                    Text('Food energy: ${app.kcalPer100} kcal / 100 g'),
                    Slider(
                      value: app.kcalPer100.toDouble(),
                      min: 250,
                      max: 450,
                      divisions: 20,
                      label: '${app.kcalPer100}',
                      onChanged: (v) =>
                          app.update(() => app.kcalPer100 = v.round()),
                    ),
                  ],
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Estimate based on the resting energy formula (70 × weight^0.75) × life-stage and activity factor. Ask your vet for medical diets.',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
          ],
        );
      },
    );
  }
}

// ───────────────────────────── Device ─────────────────────────────
class DevicePage extends StatelessWidget {
  const DevicePage({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final days = app.daysOfFood;
        final since = app.now.difference(app.lastCleaned).inDays;
        final dirty = since >= app.cleanEveryDays;
        final cs = Theme.of(context).colorScheme;
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            OneCard(
              child: Column(
                children: [
                  ListTile(
                    leading: Icon(
                      app.bleConnected
                          ? Icons.bluetooth_connected_rounded
                          : Icons.bluetooth_disabled_rounded,
                      color: app.bleConnected ? Colors.green : cs.outline,
                    ),
                    title: Text(
                      app.bleConnected
                          ? 'Feeder-S3 (BLE offline sync)'
                          : 'Out of BLE range',
                    ),
                    subtitle: Text(
                      'Last sync ${fmtDt(app.lastSync)} · config #${app.configVersion}',
                    ),
                    trailing: TextButton(
                      onPressed: () async {
                        await bleLink.sync(app);
                        app.say('BLE synced (#${app.configVersion})');
                      },
                      child: const Text('Sync'),
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.battery_full),
                    title: Text(
                      '2S pack: ${app.vbatV.toStringAsFixed(2)} V (${app.batteryPercent}%) · ${app.mainsConnected ? '12 V mains' : 'Battery'}',
                    ),
                    subtitle: LinearProgressIndicator(
                      value: app.batteryPercent / 100,
                      color: app.vbatV < 7.0 ? Colors.amber : null,
                    ),
                  ),
                ],
              ),
            ),
            const SectionTitle('Food hopper'),
            OneCard(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${app.hopperGrams} g'
                      '${days == null ? '' : ' · about ${days.toStringAsFixed(1)} days left'}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        minHeight: 10,
                        value: app.hopperGrams / AppState.hopperCapacity,
                        color: (days ?? 9) < 2 ? Colors.amber : null,
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () {
                        app.update(
                          () => app.hopperGrams = AppState.hopperCapacity,
                        );
                        app.say('Hopper marked as refilled');
                      },
                      icon: const Icon(Icons.inventory_2_outlined),
                      label: const Text('I refilled it'),
                    ),
                  ],
                ),
              ),
            ),
            const SectionTitle('Cleaning'),
            OneCard(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.cleaning_services_outlined,
                          color: dirty ? Colors.amber : Colors.green,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Last cleaned ${dateStr(app.lastCleaned)} ($since days ago)',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text('Remind me every ${app.cleanEveryDays} days'),
                    Slider(
                      value: app.cleanEveryDays.toDouble(),
                      min: 3,
                      max: 30,
                      divisions: 27,
                      label: '${app.cleanEveryDays} days',
                      onChanged: (v) =>
                          app.update(() => app.cleanEveryDays = v.round()),
                    ),
                    OutlinedButton.icon(
                      onPressed: () {
                        app.update(() => app.lastCleaned = app.now);
                        app.say('Cleaning recorded');
                      },
                      icon: const Icon(Icons.check),
                      label: const Text('I cleaned it'),
                    ),
                  ],
                ),
              ),
            ),
            const SectionTitle('Settings'),
            OneCard(
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.palette_outlined),
                    title: const Text('Theme'),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SegmentedButton<ThemeMode>(
                        segments: const [
                          ButtonSegment(
                            value: ThemeMode.system,
                            icon: Icon(Icons.brightness_auto),
                            label: Text('Auto'),
                          ),
                          ButtonSegment(
                            value: ThemeMode.light,
                            icon: Icon(Icons.light_mode_outlined),
                            label: Text('Light'),
                          ),
                          ButtonSegment(
                            value: ThemeMode.dark,
                            icon: Icon(Icons.dark_mode_outlined),
                            label: Text('Dark'),
                          ),
                        ],
                        selected: {app.themeMode},
                        onSelectionChanged: (s) =>
                            app.update(() => app.themeMode = s.first),
                      ),
                    ),
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.notifications_active_outlined),
                    title: const Text('Local alerts'),
                    subtitle: const Text(
                      'Errors, low food, cleaning, fast eating',
                    ),
                    value: app.pushAlerts,
                    onChanged: (v) => app.update(() => app.pushAlerts = v),
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.volume_up_outlined),
                    title: const Text('Feeder buzzer'),
                    value: app.soundOn,
                    onChanged: (v) => app.update(() => app.soundOn = v),
                  ),
                  if (app.soundOn)
                    ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      title: Text(
                        'Volume ${app.volume}%',
                        style: const TextStyle(fontSize: 16),
                      ),
                      subtitle: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 2,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 12,
                          ),
                          tickMarkShape: const RoundSliderTickMarkShape(
                            tickMarkRadius: 1,
                          ),
                        ),
                        child: Slider(
                          value: app.volume.toDouble(),
                          min: 0,
                          max: 100,
                          divisions: 10,
                          onChanged: (v) =>
                              app.update(() => app.volume = v.round()),
                        ),
                      ),
                    ),
                  ListTile(
                    leading: const Icon(Icons.brightness_6_outlined),
                    title: Text('Brightness ${app.brightness}%'),
                    subtitle: Slider(
                      value: app.brightness.toDouble(),
                      min: 10,
                      max: 100,
                      divisions: 9,
                      onChanged: (v) =>
                          app.update(() => app.brightness = v.round()),
                    ),
                  ),
                ],
              ),
            ),
            const SectionTitle('About'),
            const OneCard(
              child: Column(
                children: [
                  ListTile(
                    title: Text('Board'),
                    trailing: Text('ESP32-S3 + MCP23017'),
                  ),
                  Divider(height: 1),
                  ListTile(
                    title: Text('BLE Service UUID'),
                    subtitle: Text(FeederUuids.service),
                  ),
                  Divider(height: 1),
                  ListTile(title: Text('Firmware'), trailing: Text('v1.2.0')),
                ],
              ),
            ),
            const SizedBox(height: 8),
            OneCard(
              child: ExpansionTile(
                leading: const Icon(Icons.science_outlined),
                title: const Text('Demo simulator'),
                subtitle: const Text('Trigger events to try the app'),
                childrenPadding: const EdgeInsets.all(12),
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ActionChip(
                        label: const Text('Run next scheduled feeding'),
                        onPressed: () {
                          final n = app.nextFeeding;
                          if (n != null) {
                            app.say(
                              app.runFeeding(
                                n.feeding.grams,
                                FeedType.scheduled,
                              ),
                            );
                          }
                        },
                      ),
                      FilterChip(
                        label: const Text('Cat eats fast'),
                        selected: app.catEatsFast,
                        onSelected: (v) =>
                            app.update(() => app.catEatsFast = v),
                      ),
                      ActionChip(
                        label: const Text('Motor jam (DRV8833)'),
                        onPressed: () => app.addError(
                          'E01',
                          'Motor jammed, food not dispensed',
                        ),
                      ),
                      ActionChip(
                        label: const Text('HX711 error'),
                        onPressed: () => app.addError(
                          'E02',
                          'Bowl weight sensor not responding',
                        ),
                      ),
                      ActionChip(
                        label: const Text('Hopper low'),
                        onPressed: () =>
                            app.update(() => app.hopperGrams = 100),
                      ),
                      ActionChip(
                        label: const Text('Needs cleaning'),
                        onPressed: () => app.update(
                          () => app.lastCleaned = app.now.subtract(
                            Duration(days: app.cleanEveryDays + 2),
                          ),
                        ),
                      ),
                      ActionChip(
                        label: const Text('BLE out of range'),
                        onPressed: () =>
                            app.update(() => app.bleConnected = false),
                      ),
                      ActionChip(
                        label: const Text('Unplug 12V (6.92 V)'),
                        onPressed: () => app.update(() {
                          app.mainsConnected = false;
                          app.vbatV = 6.92;
                        }),
                      ),
                      ActionChip(
                        label: const Text('Reset'),
                        onPressed: app.resetDemo,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

// ───────────────────────────── Alerts page ─────────────────────────────
class AlertsPage extends StatelessWidget {
  const AlertsPage({super.key});
  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Scaffold(
          appBar: AppBar(
            leadingWidth: 84,
            leading: const OneUiBackButton(),
            title: const Text('Alerts'),
            backgroundColor: Colors.transparent,
          ),
          body: ListenableBuilder(
            listenable: app,
            builder: (context, _) {
              final list = app.alerts;
              if (list.isEmpty) {
                return const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.check_circle_outline,
                        size: 56,
                        color: Colors.green,
                      ),
                      SizedBox(height: 12),
                      Text('All good, no alerts'),
                    ],
                  ),
                );
              }
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [for (final a in list) AlertCard(a)],
              );
            },
          ),
        ),
      ),
    );
  }
}
