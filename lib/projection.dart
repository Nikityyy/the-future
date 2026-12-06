import 'dart:math' as math;

/// [polymarket] is your Polymarket wallet (see polymarket.dart).
enum Kind { fund, crypto, metal, polymarket }

/// Yearly return per asset kind: [cautious, expected, hopeful], in percent.
typedef Returns = Map<Kind, List<double>>;

const defaultReturns = <Kind, List<double>>{
  Kind.fund: [3.0, 6.5, 9.0],
  Kind.crypto: [-5.0, 7.0, 18.0],
  Kind.metal: [0.0, 3.0, 6.0],
  // Trading on prediction markets has no long record to plan on: by default
  // it neither grows nor shrinks, and the plan holds it at today's value.
  Kind.polymarket: [0.0, 0.0, 0.0],
};

const defaultInflation = 2.0;

/// What a plain savings account pays a year, in percent. Raiffeisen's online
/// daily-savings rate at several regional banks, October 2026.
const defaultSavingsRate = 1.25;

class OneOff {
  const OneOff(this.monthsFromNow, this.amount);

  /// 1 is next month.
  final int monthsFromNow;
  final double amount;
}

class Projection {
  const Projection(this.values, this.contributed);

  /// Total value at the end of every month, index 0 is today.
  final List<double> values;

  /// Start value plus everything added so far.
  final List<double> contributed;

  double get end => values.last;
  double get added => contributed.last - contributed.first;
  double get growth => end - contributed.last;
}

/// Month by month. The monthly amount goes in [addAt] of the way into each
/// month (0 at once, 1 at its end) and grows only for the rest of it; one-offs
/// go in at the start. [monthly] rises by [raisePercent] each year. With
/// [realTerms] every month's value is divided by the [inflation] from today
/// to that month, so it reads in today's money. (Taking inflation off the
/// return instead would be wrong for money added later: a euro added in
/// year 15 still loses the first 15 years of inflation by year 20.)
Projection project({
  required Map<Kind, double> start,
  required Map<Kind, double> mix,
  required double monthly,
  required int months,
  required Map<Kind, double> yearlyReturn,
  double raisePercent = 0,
  List<OneOff> oneOffs = const [],
  bool realTerms = false,
  double inflation = defaultInflation,
  double addAt = 0,
}) {
  final bal = {for (final k in Kind.values) k: start[k] ?? 0};
  final rate = {for (final k in Kind.values) k: math.pow(1 + (yearlyReturn[k] ?? 0) / 100, 1 / 12).toDouble() - 1};
  double deflate(int m) => realTerms ? math.pow(1 + inflation / 100, m / 12).toDouble() : 1;
  final values = <double>[bal.values.fold(0, (a, b) => a + b)];
  final contributed = <double>[values.first];
  var put = values.first;
  for (var m = 1; m <= months; m++) {
    final regular = monthly * math.pow(1 + raisePercent / 100, (m - 1) ~/ 12);
    final once = oneOffs.where((o) => o.monthsFromNow == m).fold(0.0, (a, o) => a + o.amount);
    put += regular + once;
    for (final k in Kind.values) {
      final share = mix[k] ?? 0;
      bal[k] = (bal[k]! + once * share) * (1 + rate[k]!) + regular * share * math.pow(1 + rate[k]!, 1 - addAt);
    }
    values.add(bal.values.fold(0.0, (a, b) => a + b) / deflate(m));
    contributed.add(put / deflate(m));
  }
  return Projection(values, contributed);
}
