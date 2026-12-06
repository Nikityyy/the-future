import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_future/demo.dart';
import 'package:the_future/polymarket.dart';
import 'package:the_future/prices.dart';
import 'package:the_future/projection.dart';
import 'package:the_future/snapshot.dart';
import 'package:the_future/state.dart';

int _s(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;
Map<String, dynamic> _move(String type, DateTime t, double usd) => {'type': type, 'timestamp': _s(t), 'usdc_size': usd};
Map<String, dynamic> _pnl(DateTime t, double? pnl, {double? fees}) => {'timestamp': _s(t), 'economic_pnl': pnl, 'fees_paid': fees};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final d1 = DateTime.utc(2026, 3, 2, 10), d2 = DateTime.utc(2026, 3, 9, 10);
  final rates = {'2026-02-27': 1.25, '2026-03-02': 1.0, '2026-03-09': 1.1};

  test('the value is the money in so far plus the result so far, in euros at each day\'s rate', () {
    final w = PolymarketWallet.from(
      '0xabc',
      activity: [_move('DEPOSIT', d1, 50), _move('DEPOSIT', d2, 55), _move('WITHDRAWAL', d2.add(const Duration(hours: 2)), 22)],
      daily: [_pnl(DateTime.utc(2026, 3, 1), 0), _pnl(DateTime.utc(2026, 3, 3), 4, fees: -0.5), _pnl(DateTime.utc(2026, 3, 8), 8)],
      hourly: [_pnl(DateTime.utc(2026, 3, 8), 7, fees: -1), _pnl(DateTime.utc(2026, 3, 10), 11, fees: -1.1)],
      openUsd: 11,
      rates: rates,
    );
    final v = {for (final (t, x) in w.line) t: x};
    expect(w.line.first, (d1.subtract(const Duration(seconds: 1)), 0.0), reason: 'nothing before the first deposit');
    expect(v[d1], 50, reason: 'the deposit at 1.0');
    expect(v[DateTime.utc(2026, 3, 3)], 54);
    expect(v[DateTime.utc(2026, 3, 8)], closeTo(57 / 1.0, 1e-9), reason: 'the hourly point replaces the daily one; 8 March has no rate of its own, so 2 March\'s');
    expect(v[d2], closeTo((105 + 7) / 1.1, 1e-9));
    expect(w.value, closeTo((50 + 55 - 22 + 11) / 1.1, 1e-9));
    expect([for (final t in w.flows) (t.side, t.amount, (t.value! * 1e6).round() / 1e6)], [('buy', 50.0, 50.0), ('buy', 55.0, 50.0), ('sell', 22.0, 20.0)]);
    expect(w.invested, closeTo(80, 1e-9));
    expect(w.fees, closeTo(0.5 / 1.0 + 0.5 / 1.0 + 0.1 / 1.1, 1e-9));
    expect(w.open, closeTo(10, 1e-9));
    expect(w.at, DateTime.utc(2026, 3, 10));
  });

  test('a point Polymarket has not covered is left out, and a wallet without deposits has no line', () {
    final w = PolymarketWallet.from('0xabc', activity: [_move('DEPOSIT', d1, 10)], daily: [_pnl(d2, null)], hourly: const [], openUsd: 0, rates: rates);
    expect(w.line.length, 2);
    expect(w.value, 10);
    expect(PolymarketWallet.from('0xabc', activity: const [], daily: [_pnl(d1, 0)], hourly: const [], openUsd: 0, rates: rates).line, isEmpty);
  });

  test('in the portfolio its value joins the history and its deposits are money added, not gain', () {
    Holding fund(double v) => Holding(name: 'F', symbol: 'F', kind: Kind.fund, amount: 1, value: v, invested: 100, pid: 'x');
    final base = Snapshot(
      generatedAt: DateTime.utc(2026, 3, 20),
      holdings: [fund(120)],
      monthly: const [],
      trades: [Trade(date: DateTime.utc(2026, 1, 5).toIso8601String(), symbol: 'F', name: 'F', kind: Kind.fund, side: 'buy', type: 'TRADE', amount: 1, value: 100)],
      history: {'month': [(DateTime.utc(2026, 2, 20), 110.0), (DateTime.utc(2026, 3, 5), 115.0), (DateTime.utc(2026, 3, 20), 120.0)]},
    );
    final w = PolymarketWallet.from('0xabc', activity: [_move('DEPOSIT', d1, 50)], daily: [_pnl(DateTime.utc(2026, 3, 15), 10)], hourly: const [], openUsd: 0, rates: const {'2026-02-27': 1.0});
    final s = base.withLine(w.holding, w.flows);
    expect([for (final p in s.history['month']!) p.$2], [110, 165, 180]);
    expect(s.value, 180);
    final c = s.change(s.history['month']!);
    expect(c.added, 50);
    expect(c.gain, closeTo(180 - 110 - 50, 1e-9), reason: 'the fund made 10, Polymarket 10');
    expect(s.feesFor().trades, 1, reason: 'a deposit is not a trade');
    expect(s.monthly.map((m) => (m.month, m.byKind[Kind.polymarket])), [('2026-01', 0.0), ('2026-03', 50.0)]);
  });

  test('a line that starts before the money came in is measured from when it did', () {
    final t = [for (var d = 1; d <= 5; d++) DateTime.utc(2026, 1, d)];
    Trade buy(DateTime d, double v) => Trade(date: d.toIso8601String(), symbol: 'P', name: 'P', kind: Kind.polymarket, side: 'buy', type: 'DEPOSIT', amount: v, value: v);
    final s = Snapshot(generatedAt: t.last, holdings: const [], monthly: const [], trades: [buy(t[2].add(const Duration(hours: 1)), 100)]);
    final pts = [(t[0], 0.0), (t[1], 0.0), (t[2], 0.0), (t[3], 110.0), (t[4], 120.0)];
    expect(fromFirstMoney(pts), pts.sublist(2));
    final c = s.change(pts);
    expect(c.gain, 20);
    expect(c.percent, closeTo(20 / (100 * 47 / 48) * 100, 1e-9), reason: 'in for 47 of the 48 hours since the money came, not a share of four days');
    expect(fromFirstMoney([(t[0], 5.0), (t[1], 0.0)]), [(t[0], 5.0), (t[1], 0.0)]);
    expect(fromFirstMoney([(t[0], 0.0), (t[1], 0.0)]), [(t[0], 0.0), (t[1], 0.0)]);
  });

  test('the Polymarket tab draws the wallet\'s own line on the history\'s moments', () async {
    final w = PolymarketWallet.from('0xabc', activity: [_move('DEPOSIT', d1, 50)], daily: [_pnl(DateTime.utc(2026, 3, 15), 10)], hourly: const [], openUsd: 0, rates: const {'2026-02-27': 1.0});
    final s = Snapshot(generatedAt: DateTime.utc(2026, 3, 20), holdings: const [], monthly: const []).withLine(w.holding, w.flows);
    final grid = [DateTime.utc(2026, 3, 1), DateTime.utc(2026, 3, 5), DateTime.utc(2026, 3, 16)];
    expect([for (final p in await kindValues(s, {Kind.polymarket}, 'month', grid)) p.$2], [0, 50, 60]);
  });

  test('loading reads every page of deposits, both profit series, the open positions and the rates', () async {
    final asked = <String>[];
    final client = MockClient((r) async {
      asked.add('${r.url.host}${r.url.path} ${r.url.queryParameters['cursor'] ?? ''}${r.url.queryParameters['interval'] ?? ''}');
      final body = switch (r.url.path) {
        '/v2/activity' when r.url.queryParameters['cursor'] == null => {
            'data': [_move('DEPOSIT', d1, 50)],
            'pagination': {'has_more': true, 'next_cursor': 'next'},
          },
        '/v2/activity' => {
            'data': [_move('DEPOSIT', d2, 10)],
            'pagination': {'has_more': false, 'next_cursor': null},
          },
        '/v2/user-pnl' => {
            'data': {
              'points': [_pnl(r.url.queryParameters['interval'] == 'max' ? DateTime.utc(2026, 3, 3) : DateTime.utc(2026, 3, 10), 5)],
            },
          },
        '/v2/value' => {
            'data': {'value': 3.3},
          },
        _ => {'rates': rates.map((k, v) => MapEntry(k, {'USD': v}))},
      };
      return http.Response(jsonEncode(body), 200);
    });
    final w = await loadPolymarket('0xabc', client: client);
    expect(w.flows.length, 2);
    expect(w.value, closeTo(65 / 1.1, 1e-9));
    expect(w.open, closeTo(3, 1e-9));
    expect(asked, containsAll(['data-api.polymarket.com/v2/activity ', 'data-api.polymarket.com/v2/activity next', 'data-api.polymarket.com/v2/user-pnl max', 'data-api.polymarket.com/v2/user-pnl 1w']));
    expect(asked.where((a) => a.startsWith('api.frankfurter.dev/v1/2026-02-23..')), hasLength(1), reason: 'rates from a week before the first deposit');
  });

  test('a plan saved before Polymarket existed keeps its returns and gives Polymarket its defaults', () async {
    SharedPreferences.setMockInitialValues({
      'plan': jsonEncode({
        'returns': {
          'fund': [1.0, 2.0, 3.0],
          'crypto': [4.0, 5.0, 6.0],
          'metal': [7.0, 8.0, 9.0],
        },
      }),
    });
    final s = AppState(await SharedPreferences.getInstance());
    expect(s.returns[Kind.fund], [1, 2, 3]);
    expect(s.returns[Kind.polymarket], defaultReturns[Kind.polymarket]);
  });

  test('the demo plans before a wallet has loaded', () {
    final s = demoSnapshot();
    expect(s.usualMonthly[Kind.polymarket], 0);
    expect(s.mix.values.fold(0.0, (a, b) => a + b), closeTo(1, 1e-9));
  });

  test('a wallet address is 0x and 40 hex digits', () {
    expect(walletPattern.hasMatch('0x3989D6bDb957955037d29535bA1321b2273b514b'), isTrue);
    expect(walletPattern.hasMatch('0x3989D6bDb957955037d29535bA1321b2273b514'), isFalse);
    expect(walletPattern.hasMatch('3989D6bDb957955037d29535bA1321b2273b514b00'), isFalse);
  });
}
