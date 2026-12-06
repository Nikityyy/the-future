import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart' show Clipboard;
import 'package:url_launcher/url_launcher.dart';

import '../format.dart';
import '../platform/haptics.dart';
import '../platform/web_glue.dart';
import '../polymarket.dart';
import '../projection.dart' show Kind;
import '../snapshot.dart';
import '../state.dart';
import '../theme.dart';
import '../ui/basics.dart';
import '../ui/chrome.dart';
import '../ui/history.dart';
import '../ui/lists.dart';

const _monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// 0x3989…514b
String shortWallet(String w) => w.length < 12 ? w : '${w.substring(0, 6)}…${w.substring(w.length - 4)}';

/// The Polymarket wallet: what it is worth, how it got there, and every
/// deposit and withdrawal.
class PolymarketPage extends StatelessWidget {
  const PolymarketPage(this.state, {super.key});

  final AppState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: state,
        builder: (context, _) {
          final (s, p) = (state.snapshot, state.polymarket);
          if (s == null || p == null) return const BackPage(child: SizedBox());
          final h = s.holdings.firstWhere((h) => h.kind == Kind.polymarket, orElse: () => p.holding);
          final deposited = p.flows.where((t) => t.side == 'buy').fold(0.0, (a, t) => a + t.value!);
          final withdrawn = p.flows.where((t) => t.side == 'sell').fold(0.0, (a, t) => a + t.value!);
          final result = p.value - p.invested;
          final name = GlobalObjectKey(p);
          Widget money(double v, {Color color = C.ink}) => Text(eur(v, cents: true), style: figures(sans(16, color: color)));

          return BackPage(
            title: 'Polymarket',
            titleKey: name,
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(child: SizedBox(height: BackPage.space())),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(p.wallet.isEmpty ? 'Sample wallet' : 'Wallet ${shortWallet(p.wallet)}', style: sans(14, color: C.ink2)),
                        const SizedBox(height: 4),
                        BlurText('Polymarket', key: name, style: serif(34, height: 1.05)),
                        const SizedBox(height: 18),
                        CountUp(h.value, cents: small(h.value), style: serif(56, tracking: -1.8)),
                        const SizedBox(height: 8),
                        if (p.invested <= 0)
                          Text('More taken out than put in', style: sans(15, color: C.ink2))
                        else
                          Text.rich(TextSpan(children: [
                            TextSpan(text: '${signedEur(h.gain, cents: small(h.value))}  (${percent(h.gainPercent)})', style: figures(sans(15, weight: FontWeight.w500, color: h.gain >= 0 ? C.greenInk : C.loss))),
                            TextSpan(text: '  on ${eur(p.invested, cents: small(h.value))} deposited', style: figures(sans(15, color: C.ink2))),
                          ])),
                        const SizedBox(height: 6),
                        Text(state.polymarketError ?? 'Polymarket\'s numbers from ${ago(p.at)}', style: sans(12.5, color: state.polymarketError == null ? C.ink3 : C.loss)),
                      ],
                    ),
                  ),
                ),
                SliverToBoxAdapter(child: ValueHistory(s, only: const {Kind.polymarket}, compare: state.compare, onCompare: state.setCompare)),
                SliverToBoxAdapter(
                  child: Group(
                    header: 'YOUR WALLET',
                    footer: 'Polymarket counts in dollars. Every amount here is in euros at the ECB rate of its own day, so the euro\'s moves are in the result, as for a fund bought in dollars.',
                    children: [
                      Row2(title: 'Deposited', trailing: money(deposited)),
                      if (withdrawn > 0) Row2(title: 'Withdrawn', trailing: money(withdrawn)),
                      Row2(title: 'Result', subtitle: 'Wins and losses, fees included', trailing: Text('${result < 0 ? '−' : '+'}${eur(result.abs(), cents: true)}', style: figures(sans(16, color: result >= 0 ? C.greenInk : C.loss)))),
                      Row2(title: 'In open positions', subtitle: 'At today\'s market prices', trailing: money(p.open)),
                      Row2(title: 'Cash', trailing: money(p.value - p.open)),
                      if (p.fees > 0) Row2(title: 'Fees paid', subtitle: 'Less the ones refunded', trailing: money(p.fees)),
                    ],
                  ),
                ),
                if (p.wallet.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Group(
                      children: [
                        Row2(title: 'Open on Polymarket', chevron: true, onTap: () => launchUrl(Uri.parse('https://polymarket.com/profile/${p.wallet}'), mode: LaunchMode.externalApplication)),
                      ],
                    ),
                  ),
                SliverToBoxAdapter(
                  child: Group(
                    header: 'DEPOSITS AND WITHDRAWALS (${p.flows.length})',
                    children: [
                      if (p.flows.isEmpty) const Row2(title: 'None yet'),
                      for (final t in p.flows.reversed) _FlowRow(t),
                    ],
                  ),
                ),
                SliverToBoxAdapter(child: SizedBox(height: 40 + browserSafeArea().bottom)),
              ],
            ),
          );
        },
      );
}

class _FlowRow extends StatelessWidget {
  const _FlowRow(this.t);
  final Trade t;

  @override
  Widget build(BuildContext context) {
    final d = DateTime.parse(t.date).toLocal();
    final dollars = hideAmounts ? '•••' : '\$${t.amount.toStringAsFixed(2)}';
    return Row2(
      title: t.side == 'buy' ? 'Deposited $dollars' : 'Withdrew $dollars',
      subtitle: '${d.day} ${_monthNames[d.month - 1]} ${d.year}',
      trailing: Text('${t.side == 'sell' ? '−' : ''}${eur(t.value!, cents: true)}', style: figures(sans(16))),
    );
  }
}

/// Asks for the wallet's address, on a page of its own so the field sits
/// well above the keyboard.
class WalletPage extends StatefulWidget {
  const WalletPage(this.state, {super.key});

  final AppState state;

  @override
  State<WalletPage> createState() => _WalletPageState();
}

class _WalletPageState extends State<WalletPage> {
  final _field = TextEditingController();
  final _title = GlobalKey();
  String? _error;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final t = (await Clipboard.getData('text/plain'))?.text?.trim();
    if (t == null || t.isEmpty) return;
    Haptics.selection();
    setState(() {
      _field.text = t;
      _error = null;
    });
  }

  void _save() {
    final w = _field.text.trim();
    if (!walletPattern.hasMatch(w)) {
      setState(() => _error = 'An address is 0x followed by 40 letters and digits, as on your Polymarket profile.');
      return;
    }
    Haptics.confirm();
    widget.state.setWallet(w.toLowerCase());
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => BackPage(
        title: 'Your wallet',
        titleKey: _title,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: BackPage.space())),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Your wallet', key: _title, style: serif(40)),
                    const SizedBox(height: 10),
                    Text(
                      'The address on your Polymarket profile, next to the copy button. It only shows what the wallet holds: nothing can be moved with it. Never enter a private key or seed phrase.',
                      style: sans(15, color: C.ink2, height: 1.45),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: CupertinoTextField(
                            controller: _field,
                            autofocus: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            placeholder: '0x…',
                            placeholderStyle: sans(16, color: C.ink3),
                            style: sans(16),
                            cursorColor: C.navy,
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                            decoration: BoxDecoration(color: C.raised, borderRadius: BorderRadius.circular(22), border: Border.all(color: C.rule)),
                            onChanged: (_) => setState(() => _error = null),
                            onSubmitted: (_) => _save(),
                          ),
                        ),
                        const SizedBox(width: 10),
                        PillButton('Paste', onTap: _paste),
                      ],
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                        child: Text(_error!, style: sans(13.5, color: C.loss, height: 1.4)),
                      ),
                    const SizedBox(height: 18),
                    AppButton('Add wallet', onTap: _save),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(child: SizedBox(height: 40 + MediaQuery.viewInsetsOf(context).bottom)),
          ],
        ),
      );
}
