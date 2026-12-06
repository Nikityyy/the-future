import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'demo.dart';
import 'format.dart' as fmt;
import 'platform/bio.dart';
import 'platform/device_key.dart';
import 'platform/web_glue.dart' show checkForAppUpdate;
import 'polymarket.dart';
import 'prices.dart' show latestPrice;
import 'projection.dart';
import 'snapshot.dart';
import 'vault.dart';

enum Mode { none, demo, live }

class SnapshotMissing implements Exception {
  const SnapshotMissing();
}

typedef OneOffEntry = ({int year, int month, double amount});

/// What you are saving towards: an amount by the end of a year. It counts
/// the money in the tab on screen: on Funds and stocks, just the funds.
typedef Goal = ({double amount, int year});

/// Everything the screens read. Plans and scenarios live here and are saved
/// as you change them; the portfolio itself only ever lives in memory and, as
/// ciphertext, in the browser's storage.
class AppState extends ChangeNotifier with WidgetsBindingObserver {
  AppState(this._prefs) {
    mode = Mode.values.byName(_prefs.getString('mode') ?? 'none');
    _loadPlan();
    wallet = _prefs.getString('polymarket');
    if (mode == Mode.demo) {
      base = demoSnapshot();
      unawaited(_loadPolymarket());
    }
    locked = mode == Mode.live;
    WidgetsBinding.instance.addObserver(this);
  }

  final SharedPreferences _prefs;
  late Mode mode;
  bool locked = false;

  /// What the screens show: the portfolio from Bitpanda, with Polymarket in it.
  Snapshot? snapshot;

  /// The portfolio from Bitpanda alone.
  Snapshot? _base;
  Snapshot? get base => _base;
  set base(Snapshot? s) {
    _base = s;
    _combine();
  }

  /// Your Polymarket wallet, when you added one.
  String? wallet;

  /// The wallet as last read; kept when Polymarket cannot be reached.
  PolymarketWallet? polymarket;
  bool polymarketLoading = false;
  String? polymarketError;
  void _combine() {
    final s = _base, b = polymarket;
    snapshot = s == null || b == null || b.line.isEmpty ? s : s.withLine(b.holding, b.flows);
  }
  bool refreshing = false;

  /// True while a pull down is refreshing, which has its own spinner.
  bool pulling = false;
  DateTime? checkedAt;

  /// When the prices on screen were read from Bitpanda; null until then.
  DateTime? get pricedAt => snapshot?.pricedAt;
  String? error;
  String? _passphrase;
  DateTime? _hiddenAt;

  // The plan.
  /// The monthly amount you set, kept for each view (all, funds, crypto...) on its own.
  Map<String, double> monthlyBy = {};
  int years = 20;
  int scenario = 1; // 0 cautious, 1 expected, 2 hopeful

  Goal? goal;
  double raisePercent = 0;
  double inflation = defaultInflation;
  double savingsRate = defaultSavingsRate;
  Returns returns = {for (final e in defaultReturns.entries) e.key: [...e.value]};
  List<OneOffEntry> oneOffs = [];

  /// Which asset kinds the Portfolio and Future pages show. Empty means all.
  Set<Kind> filter = {};

  /// Amounts show as dots.
  bool hide = false;

  /// The value chart also draws what the same money would be in MSCI World.
  bool compare = false;

  /// Locks itself once the app was away this long. 0 locks every time.
  int lockMinutes = 15;
  static const lockChoices = [0, 2, 15, 60];

  bool get ready => snapshot != null && !locked;

  /// The kinds in use: the filter, limited to what the portfolio holds.
  Set<Kind> get active => kindsIn(filter);

  /// The kinds a view with [filter] shows: the filter, limited to what the portfolio holds.
  Set<Kind> kindsIn(Set<Kind> filter) {
    final present = snapshot?.kinds ?? Kind.values.toSet();
    final f = filter.intersection(present);
    return f.isEmpty ? present : f;
  }

  /// What the view with [filter] holds today.
  double valueIn(Set<Kind> filter) => kindsIn(filter).fold(0.0, (a, k) => a + (snapshot?.valueOf(k) ?? 0));

  double get usual => usualIn(filter);
  double usualIn(Set<Kind> filter) => snapshot?.usualFor(kindsIn(filter)).roundToDouble() ?? 0;

  String _keyOf(Set<Kind> filter) => filter.isEmpty ? 'all' : ([for (final k in kindsIn(filter)) k.name]..sort()).join('+');
  String get _viewKey => _keyOf(filter);

  /// What you set for this view, if anything.
  double? get monthlyOverride => monthlyBy[_viewKey];

  double get monthly => monthlyIn(filter);

  /// The monthly amount of the view with [filter]: set by hand, or its usual.
  double monthlyIn(Set<Kind> filter) => monthlyBy[_keyOf(filter)] ?? usualIn(filter);



  List<OneOff> get oneOffsNow {
    final now = DateTime.now();
    return [
      for (final o in oneOffs)
        if ((o.year - now.year) * 12 + o.month - now.month >= 1)
          OneOff((o.year - now.year) * 12 + o.month - now.month, o.amount),
    ];
  }

  /// [real] takes inflation off, so the result reads in today's money. For
  /// the view with [filter] when given, else the one on screen.
  Projection projectionFor(int scenario, {double? monthlyAmount, int? months, bool real = false, Set<Kind>? filter}) {
    final s = snapshot!;
    final kinds = kindsIn(filter ?? this.filter);
    return project(
      start: {for (final k in kinds) k: s.valueOf(k)},
      mix: s.mixFor(kinds),
      monthly: monthlyAmount ?? monthlyIn(filter ?? this.filter),
      months: months ?? years * 12,
      yearlyReturn: {for (final k in Kind.values) k: returns[k]![scenario]},
      raisePercent: raisePercent,
      oneOffs: oneOffsNow,
      realTerms: real,
      inflation: inflation,
      addAt: addAt,
    );
  }

  /// How far into each month from today your money goes in, from the day
  /// you usually buy on. Without any buys, at once.
  double get addAt {
    final day = snapshot?.buyDay;
    if (day == null) return 0;
    final now = DateTime.now();
    final length = DateTime(now.year, now.month + 1, 0).day;
    return ((day - now.day) % length) / length;
  }

  /// Months from now to the end of [year].
  static int monthsUntil(int year) => ((year - DateTime.now().year) * 12 + 12 - DateTime.now().month).clamp(1, 1200);

  /// The year the picked scenario first reaches [g] (the goal when not
  /// given) with the money in the tab with [filter] (the one on screen when
  /// not given) and its monthly amount, or null when it does not within
  /// 100 years.
  int? goalReachedIn([Goal? g, Set<Kind>? filter]) {
    g ??= goal!;
    final v = projectionFor(scenario, months: 1200, filter: filter).values;
    final i = v.indexWhere((x) => x >= g!.amount);
    return i < 0 ? null : DateTime(DateTime.now().year, DateTime.now().month + i).year;
  }

  /// The monthly amount that reaches [g] (the goal when not given) in time
  /// in the picked scenario, counting only the tab with [filter] (the one on
  /// screen when not given): what it holds today and the money going into
  /// it. Null when no sensible amount does.
  double? monthlyForGoal([Goal? g, Set<Kind>? filter]) {
    g ??= goal!;
    final months = monthsUntil(g.year);
    bool enough(double m) => projectionFor(scenario, monthlyAmount: m, months: months, filter: filter).end >= g!.amount;
    if (enough(0)) return 0;
    var lo = 0.0, hi = 500.0;
    while (!enough(hi)) {
      hi *= 2;
      if (hi > 1e6) return null;
    }
    for (var i = 0; i < 40; i++) {
      final m = (lo + hi) / 2;
      enough(m) ? hi = m : lo = m;
    }
    return hi;
  }

  /// The same money and the same monthly amount, left in a savings account.
  Projection savingsFor() {
    final s = snapshot!;
    return project(
      start: {for (final k in active) k: s.valueOf(k)},
      mix: s.mixFor(active),
      monthly: monthly,
      months: years * 12,
      yearlyReturn: {for (final k in Kind.values) k: savingsRate},
      raisePercent: raisePercent,
      oneOffs: oneOffsNow,
      inflation: inflation,
      addAt: addAt,
    );
  }

  // Modes.

  Future<void> startDemo() async {
    mode = Mode.demo;
    base = demoSnapshot();
    locked = false;
    await _prefs.setString('mode', 'demo');
    notifyListeners();
    await _loadPolymarket();
  }

  /// Opens the sealed snapshot with [passphrase] and, if it fits, keeps the
  /// passphrase on this device sealed under [pin].
  Future<void> connect(String passphrase, String pin) async {
    final sealed = await _fetchSealed();
    final snap = Snapshot.fromJson(jsonDecode(await open(sealed, passphrase)) as Map<String, dynamic>);
    await _prefs.setString('vault', await _sealUnderPin(passphrase, pin));
    await _prefs.remove('pinFails');
    await _prefs.setString('cache', jsonEncode(sealed));
    await _prefs.setString('mode', 'live');
    mode = Mode.live;
    pinErased = false;
    _passphrase = passphrase;
    base = snap;
    locked = false;
    notifyListeners();
    unawaited(_loadPolymarket());
  }

  /// Checks the passphrase against the published snapshot before asking for a PIN.
  Future<void> checkPassphrase(String passphrase) async => open(await _fetchSealed(), passphrase);

  /// Wrong PINs allowed before this phone forgets the PIN, as on an iPhone.
  static const pinTries = 10;

  /// Wrong PINs left; counted across reloads, so starting over does not reset it.
  int get pinTriesLeft => pinTries - (_prefs.getInt('pinFails') ?? 0);

  /// True once ten wrong PINs, or a lost device key, erased the keys on this
  /// phone; the welcome screen says why.
  bool pinErased = false;

  /// The passphrase sealed under [pin], then once more under this browser's
  /// own key (see web/devicekey.js): a copy of the storage then cannot be
  /// tried against all million PINs elsewhere, and here the tries are counted.
  /// Where the browser keeps no keys, under the PIN alone.
  Future<String> _sealUnderPin(String passphrase, String pin) async {
    final inner = jsonEncode(await seal(passphrase, pin));
    final outer = await DeviceKey.wrap(inner);
    return outer == null ? inner : jsonEncode({'device': outer});
  }

  Future<bool> unlock(String pin) async {
    final stored = jsonDecode(_prefs.getString('vault')!) as Map<String, dynamic>;
    final device = stored['device'] as String?;
    final inner = device == null ? stored : switch (await DeviceKey.unwrap(device)) { final t? => jsonDecode(t) as Map<String, dynamic>, null => null };
    // The browser lost its key (site data cleared in part): the vault can never open.
    if (inner == null) {
      await _eraseKeys();
      return false;
    }
    try {
      _passphrase = await open(inner, pin);
    } on WrongSecret {
      final fails = (_prefs.getInt('pinFails') ?? 0) + 1;
      await _prefs.setInt('pinFails', fails);
      if (fails >= pinTries) await _eraseKeys();
      notifyListeners();
      return false;
    }
    await _prefs.remove('pinFails');
    // A vault from before the device key gets it now.
    if (device == null) await _prefs.setString('vault', await _sealUnderPin(_passphrase!, pin));
    await _finishUnlock();
    return true;
  }

  /// Forgets everything that opens the portfolio on this phone: the PIN and
  /// face vaults, the sealed copy and the device key. The plan stays, so
  /// connecting again with the passphrase picks up where it was.
  Future<void> _eraseKeys() async {
    for (final k in ['vault', 'bio', 'cache', 'pinFails', 'mode']) {
      await _prefs.remove(k);
    }
    await DeviceKey.erase();
    mode = Mode.none;
    base = null;
    _passphrase = null;
    locked = false;
    pinErased = true;
    notifyListeners();
  }

  // Face ID, Touch ID or fingerprint: the passkey's secret seals the passphrase a second time.

  bool bioSupported = false;

  bool get hasBio => _prefs.containsKey('bio');

  Future<void> checkBio() async {
    bioSupported = await Bio.supported();
    notifyListeners();
  }

  /// Needs the app unlocked. Returns an error message, or null when it worked.
  Future<String?> enableBio() async {
    final pass = _passphrase;
    if (pass == null) return 'Unlock the app first.';
    final id = await Bio.enroll();
    if (id == null) return 'This device cannot unlock with ${Bio.label} here. On iPhone it needs iOS 18 or later.';
    final secret = await Bio.secret(id);
    if (secret == null) return 'Cancelled.';
    await _prefs.setString('bio', jsonEncode({'id': id, 'vault': await seal(pass, secret)}));
    notifyListeners();
    return null;
  }

  Future<void> disableBio() async {
    await _prefs.remove('bio');
    notifyListeners();
  }

  /// Asks for the face or finger. False when it was cancelled or failed.
  Future<bool> unlockWithBio() async {
    try {
      final b = jsonDecode(_prefs.getString('bio')!) as Map<String, dynamic>;
      final secret = await Bio.secret(b['id'] as String);
      if (secret == null) return false;
      _passphrase = await open(b['vault'] as Map<String, dynamic>, secret);
    } catch (_) {
      return false;
    }
    await _prefs.remove('pinFails');
    await _finishUnlock();
    return true;
  }

  Future<void> _finishUnlock() async {
    final cache = _prefs.getString('cache');
    if (cache != null) {
      final text = await open(jsonDecode(cache) as Map<String, dynamic>, _passphrase!);
      base = Snapshot.fromJson(jsonDecode(text) as Map<String, dynamic>);
    }
    locked = false;
    notifyListeners();
    unawaited(refresh());
  }

  void lock() {
    if (mode != Mode.live || locked) return;
    locked = true;
    base = null;
    _passphrase = null;
    notifyListeners();
  }

  /// Reads Bitpanda's snapshot and prices again, and the Polymarket wallet.
  Future<void> refresh() async {
    if (mode == Mode.demo) return _loadPolymarket();
    if (mode != Mode.live || _passphrase == null || refreshing) return;
    refreshing = true;
    error = null;
    notifyListeners();
    checkForAppUpdate();
    final walletLoad = _loadPolymarket();
    try {
      final sealed = await _fetchSealed();
      // The same file as the one already open: nothing to decrypt.
      final same = _base != null && _prefs.getString('cache') == jsonEncode(sealed);
      final fresh = same ? _base! : Snapshot.fromJson(jsonDecode(await open(sealed, _passphrase!)) as Map<String, dynamic>);
      await _prefs.setString('cache', jsonEncode(sealed));
      // The snapshot is up to three hours old; the prices are read again now.
      final live = await Future.wait([for (final h in fresh.holdings) latestPrice(h)]);
      base = fresh.repriced(live, DateTime.now().toUtc());
      checkedAt = DateTime.now();
    } on SnapshotMissing {
      error = 'No snapshot published yet. Run the sync workflow on GitHub.';
    } on WrongSecret {
      error = 'The passphrase no longer fits the published snapshot. Disconnect and connect again.';
    } catch (_) {
      error = _base == null ? 'Could not load your portfolio.' : 'Offline. Showing your last update.';
    }
    await walletLoad;
    refreshing = false;
    notifyListeners();
  }

  /// Reads the Polymarket wallet. In the demo without a wallet,
  /// a made-up one.
  Future<void> _loadPolymarket() async {
    final w = wallet;
    if (w == null) {
      polymarket = mode == Mode.demo ? demoPolymarket() : null;
      polymarketError = null;
      _combine();
      return notifyListeners();
    }
    if (polymarketLoading) return;
    polymarketLoading = true;
    notifyListeners();
    try {
      final b = await loadPolymarket(w);
      // The wallet was changed or removed while it loaded.
      if (wallet == w) {
        polymarket = b;
        polymarketError = null;
      }
    } catch (_) {
      if (wallet == w) polymarketError = polymarket == null ? 'Polymarket could not be reached.' : 'Polymarket could not be reached. Showing the last reading.';
    }
    polymarketLoading = false;
    _combine();
    notifyListeners();
  }

  /// Adds the Polymarket wallet, or with null removes it.
  Future<void> setWallet(String? w) async {
    wallet = w;
    polymarket = null;
    polymarketError = null;
    w == null ? await _prefs.remove('polymarket') : await _prefs.setString('polymarket', w);
    _combine();
    notifyListeners();
    await _loadPolymarket();
  }

  Future<void> disconnect() async {
    await _prefs.clear();
    await DeviceKey.erase();
    mode = Mode.none;
    wallet = null;
    polymarket = null;
    polymarketError = null;
    base = null;
    _passphrase = null;
    locked = false;
    error = null;
    monthlyBy = {};
    oneOffs = [];
    filter = {};
    hide = fmt.hideAmounts = false;
    compare = false;
    goal = null;
    lockMinutes = 15;
    raisePercent = 0;
    inflation = defaultInflation;
    savingsRate = defaultSavingsRate;
    returns = {for (final e in defaultReturns.entries) e.key: [...e.value]};
    notifyListeners();
  }

  Future<Map<String, dynamic>> _fetchSealed() async {
    final res = await http.get(Uri.base.resolve('data.enc?t=${DateTime.now().millisecondsSinceEpoch}'));
    // GitHub Pages answers a missing file with its 404 page.
    if (res.statusCode != 200 || !res.body.trimLeft().startsWith('{')) throw const SnapshotMissing();
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  // The plan, saved.

  static const _keep = Object();

  /// One kind at a time: a tap shows just that kind, a tap on it again shows everything.
  void toggleKind(Kind k) {
    filter = filter.length == 1 && filter.contains(k) ? {} : {k};
    _save();
    notifyListeners();
  }

  void showAllKinds() {
    filter = {};
    _save();
    notifyListeners();
  }

  void setGoal(Goal? g) {
    goal = g;
    _save();
    notifyListeners();
  }

  void setCompare(bool v) {
    compare = v;
    _save();
    notifyListeners();
  }

  void setHide(bool v) {
    hide = fmt.hideAmounts = v;
    _save();
    notifyListeners();
  }

  void setPlan({
    Object? monthly = _keep,
    int? years,
    int? scenario,
    double? raisePercent,
    double? inflation,
    double? savingsRate,
    Returns? returns,
    List<OneOffEntry>? oneOffs,
    int? lockMinutes,
  }) {
    this.lockMinutes = lockMinutes ?? this.lockMinutes;
    if (monthly != _keep) {
      if (monthly == null) {
        monthlyBy.remove(_viewKey);
      } else {
        monthlyBy[_viewKey] = monthly as double;
      }
    }
    this.years = years ?? this.years;
    this.scenario = scenario ?? this.scenario;
    this.raisePercent = raisePercent ?? this.raisePercent;
    this.inflation = inflation ?? this.inflation;
    this.savingsRate = savingsRate ?? this.savingsRate;
    this.returns = returns ?? this.returns;
    this.oneOffs = oneOffs ?? this.oneOffs;
    notifyListeners();
    _save();
  }

  void _save() {
    _prefs.setString(
      'plan',
      jsonEncode({
        'filter': [for (final k in filter) k.name],
        'hide': hide,
        'compare': compare,
        'monthlyBy': monthlyBy,
        'years': years,
        'scenario': scenario,
        if (goal != null) 'goal': [goal!.amount, goal!.year],
        'lock': lockMinutes,
        'raise': raisePercent,
        'inflation': inflation,
        'savings': savingsRate,
        'returns': {for (final e in returns.entries) e.key.name: e.value},
        'oneOffs': [
          for (final o in oneOffs) [o.year, o.month, o.amount],
        ],
      }),
    );
  }

  void _loadPlan() {
    try {
      final j = jsonDecode(_prefs.getString('plan') ?? '{}') as Map<String, dynamic>;
      monthlyBy = {for (final e in (j['monthlyBy'] as Map<String, dynamic>? ?? {}).entries) e.key: (e.value as num).toDouble()};
      filter = {for (final n in (j['filter'] as List? ?? [])) Kind.values.byName(n as String)};
      hide = fmt.hideAmounts = j['hide'] as bool? ?? false;
      compare = j['compare'] as bool? ?? false;
      years = j['years'] as int? ?? years;
      scenario = j['scenario'] as int? ?? scenario;
      lockMinutes = j['lock'] as int? ?? 15;
      final g = j['goal'] as List?;
      goal = g == null ? null : (amount: (g[0] as num).toDouble(), year: g[1] as int);
      raisePercent = (j['raise'] as num?)?.toDouble() ?? 0;
      inflation = (j['inflation'] as num?)?.toDouble() ?? defaultInflation;
      savingsRate = (j['savings'] as num?)?.toDouble() ?? defaultSavingsRate;
      final r = j['returns'] as Map<String, dynamic>?;
      if (r != null) {
        returns = {
          // A kind added since the plan was saved starts at its defaults.
          for (final k in Kind.values) k: [for (final v in r[k.name] as List? ?? defaultReturns[k]!) (v as num).toDouble()],
        };
        // The crypto range was narrowed: carry over anyone who never changed it.
        if (returns[Kind.crypto]!.join(',') == '-10.0,8.0,25.0') returns[Kind.crypto] = [...defaultReturns[Kind.crypto]!];
      }
      oneOffs = [
        for (final o in (j['oneOffs'] as List? ?? []))
          (year: (o as List)[0] as int, month: o[1] as int, amount: (o[2] as num).toDouble()),
      ];
    } catch (_) {
      // A broken plan falls back to the defaults.
    }
  }

  // Locks itself [lockMinutes] after the app went to the background.

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final s = state;
    if (s == AppLifecycleState.hidden || s == AppLifecycleState.paused) {
      _hiddenAt ??= DateTime.now();
    } else if (s == AppLifecycleState.resumed) {
      final at = _hiddenAt;
      _hiddenAt = null;
      if (at != null && DateTime.now().difference(at) >= Duration(minutes: lockMinutes)) lock();
    }
  }
}
