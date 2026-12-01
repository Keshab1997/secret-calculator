import 'package:flutter/material.dart';

import '../models/calculator_engine.dart';
import '../services/calculator_history_store.dart';

const _background = Colors.black;
const _surface = Color(0xFF303030);
const _accent = Colors.orange;

/// History panel shown in the calculator's bottom sheet.
///
/// Purely presentational: persistence, confirmation dialogs and engine
/// actions are owned by the host screen via the callbacks.
class CalculatorHistory extends StatelessWidget {
  const CalculatorHistory({
    super.key,
    required this.entries,
    required this.historyAvailable,
    required this.unsavedHistory,
    required this.onReuse,
    required this.onRemoveEntries,
    required this.onCopy,
    required this.onClose,
  });

  final List<CalculationEntry> entries;
  final bool historyAvailable;
  final bool unsavedHistory;

  /// Reuse the entry. `resultOnly` swaps the engine to the result, otherwise
  /// the expression is restored for editing.
  final void Function(CalculationEntry entry, bool resultOnly) onReuse;

  /// Delete one entry, or every entry when `entry` is null. The host owns the
  /// confirmation dialog and persistence.
  final Future<void> Function(CalculationEntry? entry) onRemoveEntries;

  final void Function(String text) onCopy;
  final VoidCallback onClose;

  static String groupNumber(String value) {
    if (value == 'Error' || value.contains('e')) return value;
    final parts = value.split('.');
    final whole = parts.first.replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (match) => '${match[1]},',
    );
    return parts.length == 2 ? '$whole.${parts[1]}' : whole;
  }

  static String entryExpression(CalculationEntry entry) {
    final engine = CalculatorEngine()..restoreExpression(entry.expression);
    return engine.displayExpression;
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .82,
        child: Column(
          children: [
            const SizedBox(height: 12),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 16, 12, 4),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'History',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (entries.isNotEmpty || !historyAvailable)
                    IconButton(
                      tooltip: 'Clear history',
                      onPressed: () => onRemoveEntries(null),
                      icon: const Icon(
                        Icons.delete_sweep_outlined,
                        color: _accent,
                      ),
                    ),
                  IconButton(
                    tooltip: 'Close history',
                    onPressed: onClose,
                    icon: const Icon(Icons.close, color: Colors.white70),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 22,
                vertical: 8,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  unsavedHistory
                      ? 'Session only · History could not be saved'
                      : 'Saved on this device · Last 200 calculations',
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ),
            ),
            Expanded(
              child: !historyAvailable
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'History could not be read. Existing data has not been overwritten.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white70),
                        ),
                      ),
                    )
                  : entries.isEmpty
                  ? const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.history, color: _accent, size: 48),
                          SizedBox(height: 18),
                          Text(
                            'No calculations yet',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                            ),
                          ),
                          SizedBox(height: 8),
                          Text(
                            'Press = to save a calculation here.',
                            style: TextStyle(color: Colors.white54),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: entries.length,
                      separatorBuilder: (_, _) =>
                          const SizedBox(height: 10),
                      itemBuilder: (_, index) => _HistoryEntryCard(
                        entry: entries[index],
                        onReuse: onReuse,
                        onRemove: (entry) => onRemoveEntries(entry),
                        onCopy: onCopy,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryEntryCard extends StatelessWidget {
  const _HistoryEntryCard({
    required this.entry,
    required this.onReuse,
    required this.onRemove,
    required this.onCopy,
  });

  final CalculationEntry entry;
  final void Function(CalculationEntry entry, bool resultOnly) onReuse;
  final Future<void> Function(CalculationEntry entry) onRemove;
  final void Function(String text) onCopy;

  @override
  Widget build(BuildContext context) {
    final time = entry.createdAt.toLocal();
    final expression = CalculatorHistory.entryExpression(entry);
    return Material(
      color: _surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => onReuse(entry, false),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${time.day}/${time.month}/${time.year} · ${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Calculation options',
                    iconColor: Colors.white54,
                    onSelected: (action) {
                      if (action == 'expression') {
                        onReuse(entry, false);
                      }
                      if (action == 'result') {
                        onReuse(entry, true);
                      }
                      if (action == 'copy') {
                        onCopy('$expression = ${entry.result}');
                      }
                      if (action == 'delete') {
                        onRemove(entry);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'expression',
                        child: Text('Use expression'),
                      ),
                      PopupMenuItem(
                        value: 'result',
                        child: Text('Use result'),
                      ),
                      PopupMenuItem(
                        value: 'copy',
                        child: Text('Copy calculation'),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete'),
                      ),
                    ],
                  ),
                ],
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Text(
                  expression,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 16,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  '= ${CalculatorHistory.groupNumber(entry.result)}',
                  style: const TextStyle(
                    color: _accent,
                    fontSize: 26,
                    fontWeight: FontWeight.w500,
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
