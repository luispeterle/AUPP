import 'package:aupp/helpers/records-utility-functions.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Tomorrow's orange, as on the calendar widget.
const amanhaLaranja = Color(0xFFFB8C00);

/// Something with a date in the alert at the top of the Início: a boleto or
/// Pix, a card bill, an estimate, a reminder.
class AlertaLinha {
  const AlertaLinha({
    required this.dia,
    required this.icone,
    required this.titulo,
    required this.tipo,
    this.valor,
    this.onTap,
    this.acoes = const [],
  });

  final DateTime dia;
  final IconData icone;
  final String titulo;

  /// "Boleto", "Fatura", "Lembrete"...: after the value, before the day.
  final String tipo;

  /// What it costs; none for a reminder.
  final double? valor;
  final VoidCallback? onTap;
  final List<Widget> acoes;

  int get dias {
    final hoje = DateTime.now();
    return DateTime(
      dia.year,
      dia.month,
      dia.day,
    ).difference(DateTime(hoje.year, hoje.month, hoje.day)).inDays;
  }
}

/// The card at the top of the Início with what is due today, overdue or
/// tomorrow: red and blinking with anything of today or before, orange and
/// still with only tomorrow's.
class DueTodayAlert extends StatefulWidget {
  final List<AlertaLinha> linhas;

  const DueTodayAlert({super.key, required this.linhas});

  @override
  State<DueTodayAlert> createState() => _DueTodayAlertState();
}

class _DueTodayAlertState extends State<DueTodayAlert>
    with SingleTickerProviderStateMixin {
  late final AnimationController _blink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );

  bool get _urgente => widget.linhas.any((l) => l.dias <= 0);

  @override
  void initState() {
    super.initState();
    _animar();
  }

  @override
  void didUpdateWidget(DueTodayAlert old) {
    super.didUpdateWidget(old);
    _animar();
  }

  void _animar() {
    if (_urgente && !_blink.isAnimating) {
      _blink.repeat(reverse: true);
    } else if (!_urgente) {
      _blink
        ..stop()
        ..value = 1;
    }
  }

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final urgente = _urgente;
    final cor = urgente ? theme.colorScheme.error : amanhaLaranja;
    final titulo = widget.linhas.any((l) => l.dias < 0)
        ? 'Atrasado'
        : urgente
        ? 'Hoje'
        : 'Amanhã';
    final total = widget.linhas.fold<double>(
      0,
      (sum, l) => sum + (l.valor ?? 0).abs(),
    );
    return AnimatedBuilder(
      animation: _blink,
      builder: (context, child) => Container(
        decoration: BoxDecoration(
          color: cor.withValues(alpha: 0.06 + 0.08 * _blink.value),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: cor.withValues(alpha: 0.35 + 0.65 * _blink.value),
            width: 2,
          ),
        ),
        child: child,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                FadeTransition(
                  opacity: Tween(begin: 0.3, end: 1.0).animate(_blink),
                  child: Icon(Icons.notification_important, color: cor),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    titulo,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: cor,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (total > 0)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      getCurrencyValueString(total),
                      style: theme.textTheme.titleMedium?.copyWith(color: cor),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            for (final l in widget.linhas) _buildRow(theme, l),
          ],
        ),
      ),
    );
  }

  Widget _buildRow(ThemeData theme, AlertaLinha l) {
    final dias = l.dias;
    final cor = dias <= 0 ? theme.colorScheme.error : amanhaLaranja;
    final quando = switch (dias) {
      0 => 'hoje',
      1 => 'amanhã',
      _ when l.valor == null => 'atrasado',
      _ => 'venceu ${DateFormat('dd/MM').format(l.dia)}',
    };
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: l.onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(l.icone, size: 20, color: cor),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.titulo,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge,
                  ),
                  Text(
                    [
                      if (l.valor != null)
                        getCurrencyValueString(l.valor!.abs()),
                      l.tipo,
                      quando,
                    ].join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: dias == 1 ? amanhaLaranja : null,
                    ),
                  ),
                ],
              ),
            ),
            ...l.acoes,
          ],
        ),
      ),
    );
  }
}
