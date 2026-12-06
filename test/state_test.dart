import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_future/export.dart';
import 'package:the_future/format.dart';
import 'package:the_future/platform/device_key.dart';
import 'package:the_future/projection.dart';
import 'package:the_future/snapshot.dart';
import 'package:the_future/state.dart';
import 'package:the_future/vault.dart';

Future<AppState> demo([Map<String, Object> saved = const {}]) async {
  SharedPreferences.setMockInitialValues({'mode': 'demo', ...saved});
  return AppState(await SharedPreferences.getInstance());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => hideAmounts = false);

  test('the filter starts on everything and a tap picks one kind', () async {
    final s = await demo();
    expect(s.active, {Kind.fund, Kind.crypto, Kind.metal, Kind.polymarket}, reason: 'the demo has a sample Polymarket wallet');
    s.toggleKind(Kind.fund);
    expect(s.active, {Kind.fund});
    s.toggleKind(Kind.crypto);
    expect(s.active, {Kind.crypto}, reason: 'another chip switches to it, it does not add');
    s.toggleKind(Kind.crypto);
    expect(s.filter, isEmpty, reason: 'the same chip again shows everything');
  });

  test('the projection only counts the picked kinds', () async {
    final s = await demo();
    final all = s.projectionFor(1).end;
    s.toggleKind(Kind.fund);
    final funds = s.projectionFor(1).end;
    expect(funds, lessThan(all));
    expect(s.monthly, s.snapshot!.usualMonthly[Kind.fund]!.roundToDouble());
  });

  test('the filter and the hidden numbers are remembered', () async {
    final s = await demo();
    s.toggleKind(Kind.crypto);
    s.setHide(true);
    expect(eur(1234), '€•••••');
    final prefs = await SharedPreferences.getInstance();
    hideAmounts = false;
    final again = AppState(prefs);
    expect(again.filter, {Kind.crypto});
    expect(again.hide, isTrue);
    expect(hideAmounts, isTrue);
  });

  test('a savings account ends between cash and the plan, and the rate is remembered', () async {
    final s = await demo();
    await Future<void>.delayed(Duration.zero);
    final plan = s.projectionFor(1), save = s.savingsFor();
    expect(save.end, greaterThan(plan.contributed.last));
    expect(save.end, lessThan(plan.end));
    s.setPlan(savingsRate: 0);
    expect(s.savingsFor().end, closeTo(plan.contributed.last, 0.01));
    final again = await demo({'plan': '{"savings":2.5}'});
    expect(again.savingsRate, 2.5);
  });

  test('all is the sum of its parts, and each view keeps its own monthly amount', () async {
    final s = await demo();
    final all = s.projectionFor(1).end;
    var parts = 0.0;
    for (final k in s.snapshot!.kinds) {
      s.toggleKind(k);
      parts += s.projectionFor(1).end;
    }
    s.showAllKinds();
    expect(all, closeTo(parts, 1), reason: 'same money in, same returns, so the views must add up');

    s.setPlan(monthly: 1000.0);
    s.toggleKind(Kind.crypto);
    expect(s.monthly, s.snapshot!.usualFor({Kind.crypto}).roundToDouble(), reason: 'crypto does not inherit the amount set for all');
    s.setPlan(monthly: 50.0);
    s.showAllKinds();
    expect(s.monthly, 1000);
    s.toggleKind(Kind.crypto);
    expect(s.monthly, 50);
  });

  test('the Markdown export holds every holding and transaction, unmasked', () async {
    final s = await demo();
    hideAmounts = true;
    final md = exportMarkdown(s, DateTime.utc(2026, 10, 27));
    for (final h in s.snapshot!.holdings) {
      expect(md, contains('| ${h.name} | ${h.symbol} |'));
    }
    final rows = RegExp(r'^\| \d{4}-\d{2}-\d{2} ', multiLine: true).allMatches(md).length;
    expect(rows, s.snapshot!.trades.length);
    expect(s.snapshot!.trades, isNotEmpty);
    expect(md, contains(s.snapshot!.value.toStringAsFixed(2)), reason: 'hiding amounts on screen must not mask the file');
    expect(md, contains('MADE-UP DEMO NUMBERS'));
    expect(md, contains('**Check:** nothing was sold'), reason: 'the demo\'s trades cover only part of what it holds');
  });

  test('a goal says what monthly amount gets there, and that amount does', () async {
    final s = await demo();
    final year = DateTime.now().year + 10;
    s.setGoal((amount: 500000.0, year: year));
    final need = s.monthlyForGoal()!;
    expect(need, greaterThan(s.monthly), reason: '€500k in ten years needs more than the demo adds');
    s.setGoal(null);
    expect(s.monthlyForGoal((amount: 500000.0, year: year)), need, reason: 'a goal being set in the sheet, not yet saved, gives the same answer');
    s.setGoal((amount: 500000.0, year: year));
    expect(s.projectionFor(s.scenario, monthlyAmount: need, months: AppState.monthsUntil(year)).end, closeTo(500000, 1));
    s.setPlan(monthly: need + 1);
    expect(s.goalReachedIn(), lessThanOrEqualTo(year));
    s.setGoal((amount: 1000.0, year: year));
    expect(s.monthlyForGoal(), 0, reason: 'already there');
  });

  test('history change leaves out money added in the period', () async {
    final s = await demo();
    final t = s.snapshot!.trades.last;
    final at = DateTime.parse(t.date);
    final sameDay = s.snapshot!.trades.where((x) => x.date == t.date).fold(0.0, (a, x) => a + x.value!);
    expect(s.snapshot!.netAddedBetween(at.subtract(const Duration(days: 1)), at.add(const Duration(days: 1))), sameDay);
    expect(s.snapshot!.netAddedBetween(at.add(const Duration(days: 1)), at.add(const Duration(days: 2))), 0);
  });

  test('the history percent weights money by how long it was invested', () {
    // 1000 at the start, 1000 more at half time, 2100 at the end: a gain of 100
    // on 1000 + 1000 / 2 invested on average, so 6.67% (Modified Dietz).
    final t0 = DateTime.utc(2026, 1, 1), t1 = DateTime.utc(2026, 1, 31);
    final s = Snapshot(
      generatedAt: t1,
      holdings: const [],
      monthly: const [],
      trades: [Trade(date: t0.add(t1.difference(t0) ~/ 2).toIso8601String(), symbol: 'X', name: 'X', kind: Kind.fund, side: 'buy', type: 'TRADE', amount: 1, value: 1000)],
    );
    expect(2100 - 1000 - s.netAddedBetween(t0, t1), 100);
    expect(1000 + s.weightedAddedBetween(t0, t1), closeTo(1500, 1e-9));
  });

  test('the buy day is the middle day of the last half year of buys', () {
    Trade buy(DateTime d) => Trade(date: d.toIso8601String(), symbol: 'X', name: 'X', kind: Kind.fund, side: 'buy', type: 'TRADE', amount: 1, value: 100);
    final s = Snapshot(
      generatedAt: DateTime(2026, 10, 20),
      holdings: const [],
      monthly: const [],
      trades: [buy(DateTime(2025, 1, 28, 12)), buy(DateTime(2026, 7, 3, 12)), buy(DateTime(2026, 8, 3, 12)), buy(DateTime(2026, 9, 17, 12))],
    );
    expect(s.buyDay, 3);
  });

  test('every table in the export has as many cells in each row as in its header', () async {
    final s = await demo();
    final lines = exportMarkdown(s, DateTime.utc(2026, 11, 6)).split('\n');
    var tables = 0;
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('| ') || (i > 0 && lines[i - 1].startsWith('|'))) continue;
      tables++;
      final cells = '|'.allMatches(lines[i]).length;
      for (var j = i; j < lines.length && lines[j].startsWith('|'); j++) {
        expect('|'.allMatches(lines[j]).length, cells, reason: lines[j]);
      }
    }
    expect(tables, 11);
  });

  test('the export writes local times with their offset, keeps every digit and states the goal', () async {
    final s = await demo();
    final old = DateTime.utc(2020, 3, 1, 23, 30);
    Trade t(String date, double price) => Trade(date: date, symbol: 'SHIB', name: 'Shiba Inu', kind: Kind.crypto, side: 'buy', type: 'TRADE', amount: 1234567.12345678, price: price, value: 12.34);
    final snap = s.snapshot!;
    final trades = [t(old.toIso8601String(), 0.00001234), ...snap.trades];
    s.snapshot = Snapshot(generatedAt: snap.generatedAt, holdings: snap.holdings, monthly: Snapshot.monthsOf(trades), trades: trades);
    s.setGoal((amount: 100000.0, year: DateTime.now().year + 6));
    final md = exportMarkdown(s, DateTime.utc(2026, 11, 6));
    final l = old.toLocal(), o = l.timeZoneOffset;
    String two(int v) => v.toString().padLeft(2, '0');
    final when = '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}:00 ${o.isNegative ? '-' : '+'}${two(o.inHours.abs())}:${two(o.inMinutes.abs() % 60)}';
    expect(md, contains('| $when | Shiba Inu |'));
    expect(md, contains('| 1234567.12345678 | 0.00001234 | 12.34 |'), reason: 'every digit of the units and the price');
    expect(md, contains('| ${l.year}-${two(l.month)} | 0.00 | 12.34 |'), reason: 'months older than the snapshot\'s three years still count, in local time');
    expect(md, contains('- Goal: 100000.00 € by the end of ${DateTime.now().year + 6}, for the whole portfolio. Takes '));
    expect(md, contains('| Shiba Inu | SHIB | Crypto |'), reason: 'a sold-off asset still shows in the all-time table');
  });

  test('a month is the local calendar month', () {
    final t = DateTime(2026, 3, 1, 0, 30); // local, just after midnight
    final rows = Snapshot.monthsOf([Trade(date: t.toUtc().toIso8601String(), symbol: 'X', name: 'X', kind: Kind.fund, side: 'buy', type: 'TRADE', amount: 1, value: 50)]);
    expect(rows.single.month, '2026-03', reason: 'in Vienna this is still February in UTC');
  });

  test('the goal counts only the tab on screen', () async {
    final s = await demo();
    final year = DateTime.now().year + 10;
    s.setGoal((amount: 100000.0, year: year));
    final all = s.monthlyForGoal()!;
    s.toggleKind(Kind.fund);
    final funds = s.monthlyForGoal()!;
    // By hand: start from the funds alone, all new money into funds.
    final byHand = project(
      start: {Kind.fund: s.snapshot!.valueOf(Kind.fund)},
      mix: {Kind.fund: 1},
      monthly: funds,
      months: AppState.monthsUntil(year),
      yearlyReturn: {for (final k in Kind.values) k: s.returns[k]![s.scenario]},
      addAt: s.addAt,
    );
    expect(byHand.end, closeTo(100000, 1), reason: 'on the funds tab, crypto and metals do not count');
    expect(funds, greaterThan(all), reason: 'without the crypto and metals already held, it takes more');
    expect(s.monthlyForGoal(null, const {}), all, reason: 'the export asks for the whole portfolio from any tab');
  });

  group('the PIN', () {
    // A stand-in for the browser's key: whatever it sealed opens only while it exists.
    String? key;
    setUp(() {
      key = 'k1';
      DeviceKey.wrap = (t) async => '${key!}:$t';
      DeviceKey.unwrap = (t) async => key != null && t.startsWith('$key:') ? t.substring(key!.length + 1) : null;
      DeviceKey.erase = () async => key = null;
    });

    Future<AppState> locked() async {
      SharedPreferences.setMockInitialValues({
        'mode': 'live',
        'vault': jsonEncode(await seal('the passphrase', '123456', iterations: 1000)),
        'plan': jsonEncode({'years': 30}),
      });
      return AppState(await SharedPreferences.getInstance());
    }

    test('an old vault gets sealed under the device key on the first unlock', timeout: const Timeout(Duration(minutes: 2)), () async {
      final s = await locked();
      expect(await s.unlock('123456'), isTrue);
      final prefs = await SharedPreferences.getInstance();
      final vault = jsonDecode(prefs.getString('vault')!) as Map<String, dynamic>;
      expect(vault.keys, ['device'], reason: 'a copy of the storage alone cannot be tried against PINs');
      s.lock();
      expect(await s.unlock('123456'), isTrue);
    });

    test('ten wrong PINs, even across restarts, erase the keys and keep the plan', () async {
      var s = await locked();
      for (var i = 0; i < 9; i++) {
        if (i == 5) s = AppState(await SharedPreferences.getInstance()); // a reload does not reset the count
        expect(await s.unlock('000000'), isFalse);
      }
      expect(s.pinTriesLeft, 1);
      expect(await s.unlock('000000'), isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect((s.mode, s.pinErased, prefs.getString('vault'), key), (Mode.none, true, null, null));
      expect(AppState(prefs).years, 30, reason: 'the plan stays for when you connect again');
    });

    test('a right PIN resets the count', () async {
      final s = await locked();
      for (var i = 0; i < 4; i++) {
        await s.unlock('000000');
      }
      expect(await s.unlock('123456'), isTrue);
      expect(s.pinTriesLeft, AppState.pinTries);
    });

    test('a lost device key erases the vault it sealed', () async {
      final s = await locked();
      await s.unlock('123456');
      s.lock();
      key = 'another browser';
      expect(await s.unlock('123456'), isFalse);
      expect((s.mode, s.pinErased), (Mode.none, true));
    });
  });
}
