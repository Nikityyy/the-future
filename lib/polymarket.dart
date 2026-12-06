import 'dart:convert';

import 'package:http/http.dart' as http;

import 'projection.dart' show Kind;
import 'snapshot.dart';

/// A Polymarket wallet: 0x and 40 hex digits.
final walletPattern = RegExp(r'^0x[0-9a-fA-F]{40}$');

/// Your Polymarket wallet, read live from
/// Polymarket's public Data API each time the app opens or refreshes. It
/// needs no key and only reads: the address shows what the wallet holds,
/// never lets anything out of it.
///
/// Polymarket keeps books for every wallet: what went in and out, and the
/// profit or loss so far (fees, rewards and open positions marked to market
/// included). The wallet is worth the money in, less the money out, plus
/// that result. On the chain this matched the cash and positions to within
/// 0.06%, as long as the money came in as Polymarket deposits.
///
/// Polymarket counts in dollars (pUSD); every amount here is in euros at
/// the ECB's rate of its own day, so the euro moves in the line as they do
/// for a fund bought in dollars.
class PolymarketWallet {
  const PolymarketWallet({required this.wallet, required this.line, required this.flows, required this.fees, required this.open, required this.at});

  final String wallet;

  /// What the wallet was worth, oldest first, starting at 0 just before the first deposit.
  final List<(DateTime, double)> line;

  /// Deposits as buys and withdrawals as sells, in euros, oldest first.
  final List<Trade> flows;

  /// Trading fees paid, less the ones refunded.
  final double fees;

  /// What sits in open positions now; the rest of [value] is cash.
  final double open;

  /// When Polymarket last updated its books: about every hour.
  final DateTime at;

  static const name = 'Polymarket';

  double get value => line.isEmpty ? 0 : line.last.$2;
  double get invested => flows.fold(0.0, (a, t) => a + (t.side == 'sell' ? -t.value! : t.value!));

  Holding get holding => Holding(name: name, symbol: 'Polymarket', kind: Kind.polymarket, amount: 0, value: value, invested: invested, line: line);

  /// Builds the wallet's numbers from Polymarket's answers: [activity] (its
  /// deposits and withdrawals), [daily] and [hourly] (its profit and loss
  /// over time; the hourly points replace the daily ones they cover), [openUsd]
  /// (its open positions now) and [rates] (dollars per euro by day,
  /// 2026-12-04).
  factory PolymarketWallet.from(String wallet, {required List<Map<String, dynamic>> activity, required List<Map<String, dynamic>> daily, required List<Map<String, dynamic>> hourly, required double openUsd, required Map<String, double> rates}) {
    final days = rates.keys.toList()..sort();
    double rate(DateTime t) {
      final key = t.toUtc().toIso8601String().substring(0, 10);
      var lo = 0, hi = days.length - 1;
      if (days.isEmpty) return 1;
      if (days.first.compareTo(key) > 0) return rates[days.first]!;
      while (lo < hi) {
        final m = (lo + hi + 1) >> 1;
        days[m].compareTo(key) > 0 ? hi = m - 1 : lo = m;
      }
      return rates[days[lo]]!;
    }

    DateTime at(Object? s) => DateTime.fromMillisecondsSinceEpoch((s as num).toInt() * 1000, isUtc: true);
    final moves = [
      for (final a in activity)
        if (a['type'] == 'DEPOSIT' || a['type'] == 'WITHDRAWAL') (at(a['timestamp']), (a['usdc_size'] as num).toDouble() * (a['type'] == 'DEPOSIT' ? 1 : -1)),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final start = hourly.isEmpty ? null : at(hourly.first['timestamp']);
    final books = [
      for (final p in [...daily.where((p) => start == null || at(p['timestamp']).isBefore(start)), ...hourly])
        if (p['economic_pnl'] case final num pnl) (at(p['timestamp']), pnl.toDouble(), (p['fees_paid'] as num?)?.toDouble()),
    ]..sort((a, b) => a.$1.compareTo(b.$1));

    // Every deposit, withdrawal and reading of the books is a point; at each,
    // the money in so far plus the result so far.
    final line = <(DateTime, double)>[];
    var (net, pnl, fees, lastFee) = (0.0, 0.0, 0.0, 0.0);
    var (i, j) = (0, 0);
    while (i < moves.length || j < books.length) {
      final DateTime t;
      if (j >= books.length || (i < moves.length && !moves[i].$1.isAfter(books[j].$1))) {
        t = moves[i].$1;
        net += moves[i++].$2;
      } else {
        t = books[j].$1;
        pnl = books[j].$2;
        // Polymarket's fees_paid is negative and cumulative; each step is paid at its day's rate.
        if (books[j].$3 case final f?) {
          fees += (lastFee - f) / rate(t);
          lastFee = f;
        }
        j++;
      }
      // Before the first deposit there is nothing to show.
      if (line.isEmpty && net == 0) continue;
      if (line.isEmpty) line.add((t.subtract(const Duration(seconds: 1)), 0));
      final v = (net + pnl) / rate(t);
      if (line.last.$1 == t) {
        line.last = (t, v);
      } else {
        line.add((t, v));
      }
    }
    return PolymarketWallet(
      wallet: wallet,
      line: line,
      flows: [
        for (final (t, usd) in moves)
          Trade(date: t.toIso8601String(), symbol: 'Polymarket', name: name, kind: Kind.polymarket, side: usd > 0 ? 'buy' : 'sell', type: usd > 0 ? 'DEPOSIT' : 'WITHDRAWAL', amount: usd.abs(), value: usd.abs() / rate(t)),
      ],
      fees: fees,
      open: openUsd / (days.isEmpty ? 1 : rates[days.last]!),
      at: books.isEmpty ? (moves.isEmpty ? DateTime.now().toUtc() : moves.last.$1) : books.last.$1,
    );
  }
}

const _data = 'data-api.polymarket.com';

/// Reads [wallet] from Polymarket and the euro's rates from the ECB (by way
/// of Frankfurter, which lets a browser ask). Throws when either cannot be
/// reached.
Future<PolymarketWallet> loadPolymarket(String wallet, {http.Client? client}) async {
  final c = client ?? http.Client();
  try {
    Future<Map<String, dynamic>> get(String host, String path, Map<String, String> query) async {
      final res = await c.get(Uri.https(host, path, query)).timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw Exception('$host$path: HTTP ${res.statusCode}');
      return jsonDecode(res.body) as Map<String, dynamic>;
    }

    List<Map<String, dynamic>> points(Map<String, dynamic> j) => [for (final p in (j['data'] as Map<String, dynamic>)['points'] as List) p as Map<String, dynamic>];

    Future<List<Map<String, dynamic>>> moves() async {
      final out = <Map<String, dynamic>>[];
      String? cursor;
      do {
        final j = await get(_data, '/v2/activity', {
          'user': wallet,
          'type': 'DEPOSIT,WITHDRAWAL',
          'exclude_deposits_withdrawals': 'false',
          'start': '1',
          'limit': '1000',
          'cursor': ?cursor,
        });
        out.addAll([for (final a in j['data'] as List) a as Map<String, dynamic>]);
        final page = j['pagination'] as Map<String, dynamic>;
        cursor = page['has_more'] == true ? page['next_cursor'] as String? : null;
      } while (cursor != null);
      return out;
    }

    final (activity, daily, hourly, value) = await (
      moves(),
      get(_data, '/v2/user-pnl', {'user': wallet, 'interval': 'max', 'fidelity': '1d'}).then(points),
      get(_data, '/v2/user-pnl', {'user': wallet, 'interval': '1w', 'fidelity': '1h'}).then(points),
      get(_data, '/v2/value', {'user': wallet}),
    ).wait;

    final first = [
      for (final a in activity) (a['timestamp'] as num).toInt(),
      for (final p in daily) (p['timestamp'] as num).toInt(),
    ].fold<int?>(null, (a, b) => a == null || b < a ? b : a);
    final since = DateTime.fromMillisecondsSinceEpoch(((first ?? DateTime.now().millisecondsSinceEpoch ~/ 1000) - 7 * 86400) * 1000, isUtc: true);
    // The ECB has no rate on weekends and holidays: a week earlier has one.
    final fx = await get('api.frankfurter.dev', '/v1/${since.toIso8601String().substring(0, 10)}..', {'symbols': 'USD'});
    final rates = {
      for (final e in (fx['rates'] as Map<String, dynamic>).entries) e.key: ((e.value as Map<String, dynamic>)['USD'] as num).toDouble(),
    };

    return PolymarketWallet.from(
      wallet,
      activity: activity,
      daily: daily,
      hourly: hourly,
      openUsd: ((value['data'] as Map<String, dynamic>)['value'] as num).toDouble(),
      rates: rates,
    );
  } finally {
    if (client == null) c.close();
  }
}
