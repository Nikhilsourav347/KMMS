import 'package:flutter/material.dart';

import 'domain.dart';
import 'theme.dart';
import 'widgets.dart';

const completionGreen = Color(0xFF15803D);
const productionAmber = Color(0xFFA16207);

String productionStatus({required bool completed, required bool ready}) =>
    completed
    ? 'Completed'
    : ready
    ? 'Ready to Complete'
    : 'Pending';

class ProductionStatusBadge extends StatelessWidget {
  const ProductionStatusBadge({
    super.key,
    required this.completed,
    required this.ready,
    this.shortage = 0,
    this.excess = 0,
    this.ordered,
  });
  final bool completed;
  final bool ready;
  final int shortage, excess;
  final int? ordered;

  @override
  Widget build(BuildContext context) {
    String variance(int amount) =>
        '${kg(amount)} kg'
        '${ordered == null ? '' : ' (${ProgramProduction(ordered!, 0).percentageOf(amount)})'}';
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        ToneBadge(
          productionStatus(completed: completed, ready: ready),
          completed
              ? completionGreen
              : ready
              ? millBlue
              : productionAmber,
        ),
        if (completed && shortage > 0)
          ToneBadge('Shortage: ${variance(shortage)}', productionAmber),
        if (completed && excess > 0)
          ToneBadge('Excess: ${variance(excess)}', millBlue),
      ],
    );
  }
}

class QuantityCards extends StatelessWidget {
  const QuantityCards(this.quantities, {super.key, this.blue = false});

  final List<(String, String)> quantities;
  final bool blue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final background = blue
        ? dark
              ? const Color(0xFF20374F)
              : const Color(0xFFEAF1FC)
        : dark
        ? theme.colorScheme.surfaceContainerHighest
        : Colors.white;
    final columns = MediaQuery.sizeOf(context).width < 360 ? 1 : 2;
    Widget card((String, String) quantity) => Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(
            quantity.$1,
            style: theme.textTheme.bodySmall?.copyWith(
              color: dark
                  ? theme.colorScheme.onSurfaceVariant
                  : const Color(0xFF64748B),
            ),
          ),
          Text(
            quantity.$2,
            style: theme.textTheme.titleMedium?.copyWith(
              color: dark
                  ? theme.colorScheme.onSurface
                  : const Color(0xFF1E293B),
            ),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        for (var index = 0; index < quantities.length; index += columns)
          if (columns == 1)
            card(quantities[index])
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Expanded(child: card(quantities[index])),
                Expanded(
                  child: index + 1 < quantities.length
                      ? card(quantities[index + 1])
                      : const SizedBox.shrink(),
                ),
              ],
            ),
      ],
    );
  }
}

Future<String?> requestProductionReason(
  BuildContext context, {
  required String title,
  required List<Widget> details,
  required String label,
  required bool reasonRequired,
  required String action,
}) => showDialog<String>(
  context: context,
  builder: (_) => _ProductionReasonDialog(
    title: title,
    details: details,
    label: label,
    reasonRequired: reasonRequired,
    action: action,
  ),
);

class _ProductionReasonDialog extends StatefulWidget {
  const _ProductionReasonDialog({
    required this.title,
    required this.details,
    required this.label,
    required this.reasonRequired,
    required this.action,
  });

  final String title;
  final List<Widget> details;
  final String label;
  final bool reasonRequired;
  final String action;

  @override
  State<_ProductionReasonDialog> createState() =>
      _ProductionReasonDialogState();
}

class _ProductionReasonDialogState extends State<_ProductionReasonDialog> {
  final _form = GlobalKey<FormState>();
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    scrollable: true,
    content: SizedBox(
      width: 460,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            ...widget.details,
            TextFormField(
              controller: _reason,
              maxLength: 1000,
              minLines: 2,
              maxLines: 4,
              decoration: InputDecoration(labelText: widget.label),
              validator: (value) =>
                  widget.reasonRequired && (value ?? '').trim().isEmpty
                  ? 'Enter a reason to continue.'
                  : null,
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState!.validate()) {
            Navigator.pop(context, _reason.text.trim());
          }
        },
        child: Text(widget.action),
      ),
    ],
  );
}
